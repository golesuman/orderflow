"""api-handler: POST /orders -> validate SKUs -> idempotent write -> OrderPlaced.

Catalog lookup first (ITEM# rows, same single table, separate key-space):
unknown SKU -> 422 before any IDEM claim. Responses carry price snapshots
+ CDN image URLs built at read time from EDGE_DOMAIN + stored image_key.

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
EDGE_DOMAIN = os.environ.get("EDGE_DOMAIN", "")


def _resp(status, body):
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body),
    }


def image_url(image_key):
    """Full CDN URL built at read time — DynamoDB stores the dumb key only,
    so a re-created distribution never orphans catalog rows."""
    if not image_key or not EDGE_DOMAIN:
        return None
    return f"https://{EDGE_DOMAIN}/assets/{image_key}"


def _get_item(table, sku):
    return table.get_item(Key={"pk": f"ITEM#{sku}", "sk": "METADATA"}).get("Item")


def _resolve_items(table, items):
    """Validate SKUs against the catalog, snapshot price, attach image URLs.
    Returns (enriched_list, error_response)."""
    enriched = []
    for line in items:
        sku = line.get("sku") if isinstance(line, dict) else None
        qty = line.get("qty", 1) if isinstance(line, dict) else 1
        if not sku:
            return None, _resp(422, {"error": "each item needs sku and qty"})
        item = _get_item(table, sku)
        if not item:
            return None, _resp(422, {"error": f"unknown sku: {sku}"})
        enriched.append({
            "sku": sku,
            "qty": qty,
            "name": item.get("name", sku),
            "price": int(item.get("price", 0)),  # DynamoDB Number -> Decimal, not JSON-safe
            "image_url": image_url(item.get("image_key")),
        })
    return enriched, None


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


def _clean(o):
    """DynamoDB Numbers come back as Decimal — not JSON-serializable."""
    import decimal
    if isinstance(o, decimal.Decimal):
        return int(o)
    if isinstance(o, dict):
        return {k: _clean(v) for k, v in o.items()}
    if isinstance(o, list):
        return [_clean(v) for v in o]
    return o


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

    # Fail fast on unknown SKUs — before claiming an idempotency key.
    # Enriched lines carry a price snapshot + CDN image URLs.
    enriched, err = _resolve_items(table, items)
    if err:
        return err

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
            _write_order(table, order_id, customer_id, enriched, now)
            _emit(order_id)
            logger.info("recovered dead writer", extra={"order_id": order_id})
            return _resp(201, {"order_id": order_id, "items": enriched, "recovered": True})
        if order.get("status") == "CREATED":
            # Write happened, emit may have been lost. Re-emit is safe:
            # consumers dedupe via conditional writes.
            _emit(claimed_id)
            logger.info("re-emitted lost event", extra={"order_id": claimed_id})
            return _resp(200, {"order_id": claimed_id, "items": _clean(order.get("items", enriched)), "deduplicated": True, "reemitted": True})
        logger.info("duplicate suppressed", extra={"key": idem_key})
        return _resp(200, {"order_id": claimed_id, "items": _clean(order.get("items", enriched)), "deduplicated": True})

    _write_order(table, order_id, customer_id, enriched, now)
    _emit(order_id)
    logger.info("order placed", extra={"order_id": order_id})
    return _resp(201, {"order_id": order_id, "items": enriched})
