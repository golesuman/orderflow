"""inventory: OrderPlaced -> reserve stock -> InventoryReserved.

EventBridge invokes Lambda with the event as-is.
Conditional update CREATED->RESERVED makes retries safe. Failures raise
so EventBridge redrives to the DLQ (max 3 attempts).
"""
import json
import os
import time

import boto3
from aws_lambda_powertools import Logger
from botocore.exceptions import ClientError

logger = Logger()
_ddb = boto3.resource("dynamodb")
_events = boto3.client("events")

TABLE = os.environ["TABLE_NAME"]
BUS = os.environ["BUS_NAME"]


def handler(event, context):
    detail = event.get("detail") or {}
    if isinstance(detail, str):
        detail = json.loads(detail)
    order_id = detail.get("order_id")
    if not order_id:
        logger.warning("no order_id in event, skipping")
        return {"ok": True, "skipped": True}

    now = int(time.time())
    try:
        _ddb.Table(TABLE).update_item(
            Key={"pk": f"ORDER#{order_id}", "sk": "METADATA"},
            UpdateExpression="SET #s = :new, gsi1pk = :g, gsi1sk = :gs",
            ConditionExpression="#s = :old",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={
                ":old": "CREATED",
                ":new": "RESERVED",
                ":g": "STATUS#RESERVED",
                ":gs": f"{now}#{order_id}",
            },
        )
    except ClientError as exc:
        if exc.response["Error"]["Code"] == "ConditionalCheckFailedException":
            logger.info("already reserved, skipping", extra={"order_id": order_id})
            return {"ok": True, "deduplicated": True}
        raise

    _events.put_events(
        Entries=[{
            "Source": "orderflow.inventory",
            "DetailType": "InventoryReserved",
            "Detail": json.dumps({"order_id": order_id}),
            "EventBusName": BUS,
        }]
    )
    logger.info("reserved", extra={"order_id": order_id})
    return {"ok": True, "order_id": order_id}
