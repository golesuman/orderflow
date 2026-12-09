"""publisher: DynamoDB Streams -> EventBridge.

The order write is the source of truth. Stream records are retried by Lambda
until publication succeeds, closing the old write-then-PutEvents gap that could
leave an order stuck in CREATED with no event.

Emits:
  INSERT CREATED   -> OrderPlaced
  MODIFY RESERVED  -> InventoryReserved
  MODIFY REJECTED  -> InventoryRejected
"""
import json
import os
import time

import boto3
from aws_lambda_powertools import Logger

logger = Logger()
_events = boto3.client("events")

BUS = os.environ["BUS_NAME"]
MAX_ATTEMPTS = 3


def _publish(source, detail_type, order_id):
    detail = json.dumps({"order_id": order_id})
    last_errors = None
    for attempt in range(1, MAX_ATTEMPTS + 1):
        response = _events.put_events(
            Entries=[{
                "Source": source,
                "DetailType": detail_type,
                "Detail": detail,
                "EventBusName": BUS,
            }]
        )
        failed = response.get("FailedEntryCount", 0)
        if not failed:
            return
        last_errors = response.get("Entries", [])
        logger.warning(
            "event publish failed, retrying",
            extra={"detail_type": detail_type, "attempt": attempt, "errors": last_errors},
        )
        time.sleep(0.05 * (2 ** (attempt - 1)))
    raise RuntimeError(f"event publish failed after {MAX_ATTEMPTS} attempts: {last_errors}")


def handler(event, context):
    for record in event.get("Records", []):
        if record.get("eventSource") != "aws:dynamodb":
            continue
        event_name = record.get("eventName")
        new_image = record.get("dynamodb", {}).get("NewImage") or {}
        pk = new_image.get("pk", {}).get("S", "")
        sk = new_image.get("sk", {}).get("S", "")
        if not (pk.startswith("ORDER#") and sk == "METADATA"):
            continue
        order_id = new_image.get("order_id", {}).get("S", "")
        status = new_image.get("status", {}).get("S", "")
        if not order_id:
            continue

        if event_name == "INSERT" and status == "CREATED":
            _publish("orderflow.api", "OrderPlaced", order_id)
        elif event_name == "MODIFY" and status == "RESERVED":
            _publish("orderflow.inventory", "InventoryReserved", order_id)
        elif event_name == "MODIFY" and status == "REJECTED":
            _publish("orderflow.inventory", "InventoryRejected", order_id)
        else:
            logger.debug("ignored stream record", extra={"event_name": event_name, "status": status})
    return {"ok": True}
