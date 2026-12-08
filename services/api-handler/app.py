"""api-handler: POST /orders -> validate -> idempotent write -> OrderPlaced.

Thin events (ids only). Delivery is at-least-once; consumers dedupe via
conditional writes, so re-emits are safe no-ops.

Duplicate-Key branches (same Idempotency-Key seen before):
  - order missing          -> dead writer claimed IDEM but never wrote;
                              write the order fresh and emit (recovered).
  - order still CREATED     -> write happened, emit may have been lost;
                              re-emit OrderPlaced (reemitted).
  - order RESERVED/NOTIFIED -> work already happened; return as-is.
"""
import json
import os
import time
import uuid

import boto3
from aws_lambda_powertools import Logger
from botocore.exceptions import ClientError

logger = Logger()
_ddb = boto3.resource("dynamodb")
_events = boto3.client("events")

TABLE = os.environ["TABLE_NAME"]
BUS = os.environ["BUS_NAME"]


def _resp(status, body):
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body),
    }


def _idem_key(event):
    headers = event.get("headers") or {}
    lowered = {str(k).lower(): v for k, v in headers.items()}
    return lowered.get("idempotency-key")


def _write_order(table, order_id, customer_id, items, now):
    table.put_item(
        Item={
            "pk": f"ORDER#{order_id}",
            "sk": "METADATA",
            "order_id": order_id,
            "customer_id": customer_id,
            "items": items,
            "status": "CREATED",
            "gsi1pk": "STATUS#CREATED",
            "gsi1sk": f"{now}#{order_id}",
            "created_at": now,
        }
    )


def _emit(order_id):
    _events.put_events(
        Entries=[{
            "Source": "orderflow.api",
            "DetailType": "OrderPlaced",
            "Detail": json.dumps({"order_id": order_id}),
            "EventBusName": BUS,
        }]
    )


def _get_order(table, order_id):
    if not order_id:
        return {}
    return table.get_item(Key={"pk": f"ORDER#{order_id}", "sk": "METADATA"}).get("Item", {})


def handler(event, context):
    try:
        body = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return _resp(400, {"error": "invalid JSON"})

    items = body.get("items")
    customer_id = body.get("customer_id")
    if not items or not isinstance(items, list) or not customer_id:
        return _resp(422, {"error": "items[] and customer_id required"})

    idem_key = _idem_key(event)
    if not idem_key:
        return _resp(422, {"error": "Idempotency-Key header required"})

    table = _ddb.Table(TABLE)
    now = int(time.time())
    order_id = f"ord_{uuid.uuid4().hex[:12]}"
    idem_pk = f"IDEM#{idem_key}"

    # Claim the idempotency record first. Loser of a race reads the winner.
    try:
        table.put_item(
            Item={
                "pk": idem_pk,
                "sk": "IDEM",
                "order_id": order_id,
                "created_at": now,
                "expires_at": now + 86400,  # TTL: 24h replay window
            },
            ConditionExpression="attribute_not_exists(pk)",
        )
    except ClientError as exc:
        if exc.response["Error"]["Code"] != "ConditionalCheckFailedException":
            raise
        existing = table.get_item(Key={"pk": idem_pk, "sk": "IDEM"}).get("Item", {})
        claimed_id = existing.get("order_id")
        order = _get_order(table, claimed_id)
        if not order:
            # Dead writer: IDEM claimed but order never written. Recover by
            # writing it now under the claimed id and emitting.
            order_id = claimed_id or f"ord_{uuid.uuid4().hex[:12]}"
            _write_order(table, order_id, customer_id, items, now)
            _emit(order_id)
            logger.info("recovered dead writer", extra={"order_id": order_id})
            return _resp(201, {"order_id": order_id, "recovered": True})
        if order.get("status") == "CREATED":
            # Write happened, emit may have been lost. Re-emit is safe:
            # consumers dedupe via conditional writes.
            _emit(claimed_id)
            logger.info("re-emitted lost event", extra={"order_id": claimed_id})
            return _resp(200, {"order_id": claimed_id, "deduplicated": True, "reemitted": True})
        logger.info("duplicate suppressed", extra={"key": idem_key})
        return _resp(200, {"order_id": claimed_id, "deduplicated": True})

    _write_order(table, order_id, customer_id, items, now)
    _emit(order_id)
    logger.info("order placed", extra={"order_id": order_id})
    return _resp(201, {"order_id": order_id})
