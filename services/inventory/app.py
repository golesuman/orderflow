"""inventory: OrderPlaced -> atomically reserve stock -> RESERVED / REJECTED.

The stock decrement and the CREATED -> RESERVED transition are one DynamoDB
transaction. Duplicate events are safe: the order-status condition fails before
any stock is touched. An out-of-stock condition marks the order REJECTED; the
stream publisher emits InventoryRejected so the notifier can tell the customer.
"""
import decimal
import json
import os

import boto3
from aws_lambda_powertools import Logger
from botocore.exceptions import ClientError

logger = Logger()
_ddb = boto3.resource("dynamodb")
# Use a raw client for TransactWriteItems: the resource client applies the
# resource type serializer, which double-wraps AttributeValue dicts.
_ddb_client = boto3.client("dynamodb")

TABLE = os.environ["TABLE_NAME"]
MAX_LINES = 50


def _quantities(order):
    quantities = {}
    for line in order.get("items", []):
        if not isinstance(line, dict):
            raise ValueError("invalid order line")
        sku = line.get("sku")
        qty = line.get("qty")
        # DynamoDB resource reads numbers back as Decimal, not int.
        if isinstance(qty, decimal.Decimal) and qty == qty.to_integral_value():
            qty = int(qty)
        if not isinstance(sku, str) or not sku or isinstance(qty, bool) or not isinstance(qty, int) or qty <= 0:
            raise ValueError("invalid order line")
        quantities[sku] = quantities.get(sku, 0) + qty
    if not quantities or len(quantities) > MAX_LINES:
        raise ValueError("invalid item count")
    return quantities


def _set_status(table, order_id, old, new):
    try:
        table.update_item(
            Key={"pk": f"ORDER#{order_id}", "sk": "METADATA"},
            UpdateExpression="SET #s = :new",
            ConditionExpression="#s = :old",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={":old": old, ":new": new},
        )
        return True
    except ClientError as exc:
        if exc.response["Error"]["Code"] == "ConditionalCheckFailedException":
            return False
        raise


def handler(event, context):
    detail = event.get("detail") or {}
    if isinstance(detail, str):
        detail = json.loads(detail)
    order_id = detail.get("order_id")
    if not order_id:
        logger.warning("no order_id in event, skipping")
        return {"ok": True, "skipped": True}

    table = _ddb.Table(TABLE)
    order = table.get_item(
        Key={"pk": f"ORDER#{order_id}", "sk": "METADATA"}, ConsistentRead=True
    ).get("Item")
    if not order:
        raise RuntimeError(f"order {order_id} not found")

    status = order.get("status")
    if status != "CREATED":
        logger.info("already processed, skipping", extra={"order_id": order_id, "status": status})
        return {"ok": True, "deduplicated": True, "status": status}

    quantities = _quantities(order)

    transact = []
    for sku, qty in quantities.items():
        transact.append({
            "Update": {
                "TableName": TABLE,
                "Key": {"pk": {"S": f"ITEM#{sku}"}, "sk": {"S": "METADATA"}},
                "UpdateExpression": "ADD stock :neg",
                "ConditionExpression": "stock >= :qty",
                "ExpressionAttributeValues": {
                    ":neg": {"N": str(-qty)},
                    ":qty": {"N": str(qty)},
                },
            }
        })
    transact.append({
        "Update": {
            "TableName": TABLE,
            "Key": {"pk": {"S": f"ORDER#{order_id}"}, "sk": {"S": "METADATA"}},
            "UpdateExpression": "SET #s = :new",
            "ConditionExpression": "#s = :old",
            "ExpressionAttributeNames": {"#s": "status"},
            "ExpressionAttributeValues": {":new": {"S": "RESERVED"}, ":old": {"S": "CREATED"}},
        }
    })

    try:
        _ddb_client.transact_write_items(TransactItems=transact)
    except ClientError as exc:
        if exc.response["Error"]["Code"] != "TransactionCanceledException":
            raise
        reasons = exc.response.get("CancellationReasons", [])
        codes = [r.get("Code", "None") for r in reasons]
        # Transient transaction conflicts should be retried by EventBridge, not
        # converted into a permanent rejection.
        if any(code in {"TransactionConflict", "ProvisionedThroughputExceeded", "ThrottlingError"} for code in codes):
            raise
        # The order was already processed by another delivery.
        if reasons and reasons[-1].get("Code") == "ConditionalCheckFailed":
            logger.info("order no longer CREATED, skipping", extra={"order_id": order_id})
            return {"ok": True, "deduplicated": True}
        # At least one SKU failed its stock condition. Mark the order rejected;
        # the stream publisher will emit InventoryRejected.
        if _set_status(table, order_id, "CREATED", "REJECTED"):
            logger.info("out of stock", extra={"order_id": order_id, "reasons": reasons})
            return {"ok": True, "rejected": True}
        logger.info("rejection raced with another worker", extra={"order_id": order_id})
        return {"ok": True, "deduplicated": True}

    logger.info("reserved", extra={"order_id": order_id})
    return {"ok": True, "order_id": order_id}
