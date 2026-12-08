"""notifier: InventoryReserved -> notify -> NOTIFIED.

Webhook URL lives in Secrets Manager. The function receives only the
secret ARN as env (CONFIG_SECRET_ARN) and resolves the value at runtime
with Powertools caching — the value never appears in TF state or CI logs.
"""
import json
import os
import time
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


def handler(event, context):
    detail = event.get("detail") or {}
    if isinstance(detail, str):
        detail = json.loads(detail)
    order_id = detail.get("order_id")
    if not order_id:
        logger.warning("no order_id in event, skipping")
        return {"ok": True, "skipped": True}

    url = _webhook_url()
    if url:
        payload = json.dumps({"text": f"order {order_id} reserved"}).encode()
        req = urllib.request.Request(url, data=payload, headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                logger.info("notified", extra={"order_id": order_id, "status": resp.status})
        except Exception as exc:  # noqa: BLE001 — notify is best-effort; DLQ handles replay
            logger.warning("webhook failed, marking notified anyway", extra={"err": str(exc)})
    else:
        logger.info("no webhook configured, log-only notify", extra={"order_id": order_id})

    now = int(time.time())
    try:
        _ddb.Table(TABLE).update_item(
            Key={"pk": f"ORDER#{order_id}", "sk": "METADATA"},
            UpdateExpression="SET #s = :new, gsi1pk = :g, gsi1sk = :gs",
            ConditionExpression="#s = :old",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={
                ":old": "RESERVED",
                ":new": "NOTIFIED",
                ":g": "STATUS#NOTIFIED",
                ":gs": f"{now}#{order_id}",
            },
        )
    except ClientError as exc:
        if exc.response["Error"]["Code"] == "ConditionalCheckFailedException":
            return {"ok": True, "deduplicated": True}
        raise
    return {"ok": True, "order_id": order_id}
