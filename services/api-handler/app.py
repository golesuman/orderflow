"""api-handler: POST /orders -> validate catalog -> idempotent write -> OrderPlaced.

The order write is the only side effect. A DynamoDB Streams publisher turns the
new CREATED order into an OrderPlaced event, so an order can never be persisted
without its event being retried. Delivery is at-least-once; consumers dedupe via
conditional writes.

Duplicate-Key branches (same Idempotency-Key + customer):
  - order missing          -> dead writer claimed IDEM but never wrote;
                              write the order fresh (stream publishes).
  - order still CREATED     -> write happened; the stream publisher owns the
                              event, so return the current state.
  - order RESERVED/...      -> work already happened; return as-is.
"""
import hashlib
import json
import os
import time
import uuid

import boto3
from aws_lambda_powertools import Logger
from botocore.exceptions import ClientError

logger = Logger()
_ddb = boto3.resource("dynamodb")

TABLE = os.environ["TABLE_NAME"]
EDGE_DOMAIN = os.environ.get("EDGE_DOMAIN", "")

MAX_ITEMS = 50
MAX_QTY = 1000
MAX_CUSTOMER_ID = 128
MAX_IDEM_KEY = 200
BATCH_SIZE = 100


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


def _idem_pk(customer_id, idem_key):
    """Scope idempotency to the customer and hash the client key so the
    partition key is bounded and two customers cannot collide."""
    digest = hashlib.sha256(f"{customer_id}\0{idem_key}".encode()).hexdigest()
    return f"IDEM#{digest}"


def _parse_request(event):
    try:
        body = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return None, None, _resp(400, {"error": "invalid JSON"})
    if not isinstance(body, dict):
        return None, None, _resp(400, {"error": "JSON object required"})

    customer_id = body.get("customer_id")
    if not isinstance(customer_id, str) or not (1 <= len(customer_id) <= MAX_CUSTOMER_ID):
        return None, None, _resp(422, {"error": f"customer_id must be 1-{MAX_CUSTOMER_ID} chars"})

    items = body.get("items")
    if not isinstance(items, list) or not (1 <= len(items) <= MAX_ITEMS):
        return None, None, _resp(422, {"error": f"items[] must contain 1-{MAX_ITEMS} lines"})

    parsed = []
    for line in items:
        if not isinstance(line, dict):
            return None, None, _resp(422, {"error": "each item must be an object"})
        sku = line.get("sku")
        qty = line.get("qty", 1)
        if not isinstance(sku, str) or not (1 <= len(sku.strip()) <= 128):
            return None, None, _resp(422, {"error": "each item needs a valid sku"})
        if isinstance(qty, bool) or not isinstance(qty, int) or not (1 <= qty <= MAX_QTY):
            return None, None, _resp(422, {"error": f"qty must be an integer 1-{MAX_QTY}"})
        parsed.append({"sku": sku.strip(), "qty": qty})

    headers = event.get("headers") or {}
    idem_key = {str(k).lower(): v for k, v in headers.items()}.get("idempotency-key")
    if not isinstance(idem_key, str) or not (1 <= len(idem_key) <= MAX_IDEM_KEY):
        return None, None, _resp(422, {"error": f"Idempotency-Key header is required (1-{MAX_IDEM_KEY} chars)"})

    return customer_id, parsed, None


def _get_catalog(table, skus):
    """BatchGetItem the catalog (max 100 keys) instead of one GetItem per line."""
    unique = list(dict.fromkeys(skus))
    pending = [{"pk": f"ITEM#{sku}", "sk": "METADATA"} for sku in unique]
    found = {}
    for attempt in range(4):
        response = table.meta.client.batch_get_item(
            RequestItems={TABLE: {"Keys": pending, "ConsistentRead": False}}
        )
        for raw in response.get("Responses", {}).get(TABLE, []):
            found[raw["pk"]] = raw
        pending = response.get("UnprocessedKeys", {}).get(TABLE, {}).get("Keys", [])
        if not pending:
            break
        time.sleep(0.05 * (2 ** attempt))
    if pending:
        raise RuntimeError("catalog lookup left unprocessed keys")
    return found


def _resolve_items(table, lines):
    """Validate SKUs against the catalog, snapshot price, attach image URLs."""
    catalog = _get_catalog(table, [line["sku"] for line in lines])
    enriched = []
    for line in lines:
        item = catalog.get(f"ITEM#{line['sku']}")
        if not item:
            return None, _resp(422, {"error": f"unknown sku: {line['sku']}"})
        enriched.append({
            "sku": line["sku"],
            "qty": line["qty"],
            "name": item.get("name", line["sku"]),
            "price": int(item.get("price", 0)),  # DynamoDB Number -> Decimal, not JSON-safe
            "image_url": image_url(item.get("image_key")),
        })
    return enriched, None


def _write_order(table, order_id, customer_id, items, now):
    table.put_item(
        Item={
            "pk": f"ORDER#{order_id}",
            "sk": "METADATA",
            "order_id": order_id,
            "customer_id": customer_id,
            "items": items,
            "status": "CREATED",
            "created_at": now,
        },
        ConditionExpression="attribute_not_exists(pk)",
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
    customer_id, lines, err = _parse_request(event)
    if err:
        return err

    headers = event.get("headers") or {}
    idem_key = {str(k).lower(): v for k, v in headers.items()}.get("idempotency-key")
    table = _ddb.Table(TABLE)

    enriched, err = _resolve_items(table, lines)
    if err:
        return err

    now = int(time.time())
    order_id = f"ord_{uuid.uuid4().hex}"
    idem_pk = _idem_pk(customer_id, idem_key)

    # Claim the idempotency record first. Loser of a race reads the winner.
    try:
        table.put_item(
            Item={
                "pk": idem_pk,
                "sk": "IDEM",
                "order_id": order_id,
                "customer_id": customer_id,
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
        if not claimed_id:
            logger.error("idempotency record missing order_id", extra={"idem_pk": idem_pk})
            return _resp(500, {"error": "idempotency record is corrupt"})
        order = _get_order(table, claimed_id)
        if order and order.get("customer_id") not in (None, customer_id):
            logger.error("idempotency record belongs to another customer", extra={"idem_pk": idem_pk})
            return _resp(409, {"error": "idempotency key conflict"})
        if not order:
            # Dead writer: IDEM claimed but order never written. Recover by
            # writing it now under the claimed id; the stream publishes.
            order_id = claimed_id or f"ord_{uuid.uuid4().hex}"
            try:
                _write_order(table, order_id, customer_id, enriched, now)
            except ClientError as write_exc:
                if write_exc.response["Error"]["Code"] != "ConditionalCheckFailedException":
                    raise
                order = _get_order(table, order_id)
                if not order:
                    raise
                if order.get("customer_id") not in (None, customer_id):
                    logger.error("order id collision across customers", extra={"order_id": order_id})
                    return _resp(409, {"error": "order id collision"})
                return _resp(200, {"order_id": order_id, "items": _clean(order.get("items", enriched)), "status": order.get("status"), "deduplicated": True})
            logger.info("recovered dead writer", extra={"order_id": order_id})
            return _resp(201, {"order_id": order_id, "items": enriched, "status": "CREATED", "recovered": True})
        return _resp(200, {
            "order_id": claimed_id,
            "items": _clean(order.get("items", enriched)),
            "status": order.get("status"),
            "deduplicated": True,
        })

    _write_order(table, order_id, customer_id, enriched, now)
    logger.info("order placed", extra={"order_id": order_id})
    return _resp(201, {"order_id": order_id, "items": enriched, "status": "CREATED"})
