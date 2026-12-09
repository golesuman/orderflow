"""notifier: InventoryReserved / InventoryRejected -> webhook -> status update.

Webhook URL lives in Secrets Manager; only the secret ARN is passed as env.
If the webhook fails, the function raises so EventBridge retries and eventually
sends the event to the DLQ — a notification is never silently marked delivered.
"""
import json
import os
import urllib.request

import boto3
from aws_lambda_powertools import Logger
from aws_lambda_powertools.utilities import parameters
from botocore.exceptions import ClientError

logger = Logger()
_ddb = boto3.resource("dynamodb")

TABLE = os.environ["TABLE_NAME"]
SECRET_ARN = os.environ.get("CONFIG_SECRET_ARN", "")


def _webhook_url():
    if not SECRET_ARN:
        return ""
    secret = parameters.get_secret(SECRET_ARN, max_age=300)
    try:
        return json.loads(secret).get("webhook_url", "")
    except (json.JSONDecodeError, AttributeError):
        return secret if isinstance(secret, str) else ""


def _notify(url, order_id, detail_type):
    if detail_type == "InventoryRejected":
        text = f"order {order_id} rejected (out of stock)"
    else:
        text = f"order {order_id} reserved"
    payload = json.dumps({"text": text}).encode()
    req = urllib.request.Request(url, data=payload, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=5) as resp:
        logger.info("notified", extra={"order_id": order_id, "status": resp.status, "detail_type": detail_type})


def handler(event, context):
    detail = event.get("detail") or {}
    if isinstance(detail, str):
        detail = json.loads(detail)
    order_id = detail.get("order_id")
    detail_type = event.get("detail-type") or ""
    if not order_id:
        logger.warning("no order_id in event, skipping")
        return {"ok": True, "skipped": True}
    if detail_type not in {"InventoryReserved", "InventoryRejected"}:
        logger.warning("unexpected detail-type, skipping", extra={"detail_type": detail_type})
        return {"ok": True, "skipped": True}

    url = _webhook_url()
    if url:
        try:
            _notify(url, order_id, detail_type)
        except Exception as exc:  # noqa: BLE001 — raise so EventBridge retries / DLQs
            logger.error("webhook failed", extra={"order_id": order_id, "err": str(exc)})
            raise RuntimeError("webhook delivery failed") from exc
    else:
        logger.info("no webhook configured, log-only notify", extra={"order_id": order_id})

    if detail_type == "InventoryRejected":
        # The order is terminal (REJECTED); nothing else to transition.
        return {"ok": True, "rejected": True}

    try:
        _ddb.Table(TABLE).update_item(
            Key={"pk": f"ORDER#{order_id}", "sk": "METADATA"},
            UpdateExpression="SET #s = :new",
            ConditionExpression="#s = :old",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={":old": "RESERVED", ":new": "NOTIFIED"},
        )
    except ClientError as exc:
        if exc.response["Error"]["Code"] == "ConditionalCheckFailedException":
            logger.info("already notified, skipping", extra={"order_id": order_id})
            return {"ok": True, "deduplicated": True}
        raise
    return {"ok": True, "order_id": order_id}
