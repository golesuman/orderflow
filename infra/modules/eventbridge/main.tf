# Custom EventBridge bus: OrderPlaced -> inventory -> InventoryReserved/Rejected -> notifier.
# Separate rules (no cross-talk). Per-rule DLQ, 7-day archive for replay.

resource "aws_cloudwatch_event_bus" "orders" {
  name = "${var.project}-orders-${var.env}"
  tags = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_sqs_queue" "dlq" {
  name                      = "${var.project}-orders-dlq-${var.env}"
  message_retention_seconds = 1209600 # 14d for redrive window
  tags                      = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_event_rule" "order_placed" {
  name           = "${var.project}-order-placed-${var.env}"
  event_bus_name = aws_cloudwatch_event_bus.orders.name
  event_pattern = jsonencode({
    source      = ["orderflow.api"]
    detail-type = ["OrderPlaced"]
  })
  tags = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_event_target" "inventory" {
  rule           = aws_cloudwatch_event_rule.order_placed.name
  event_bus_name = aws_cloudwatch_event_bus.orders.name
  target_id      = "inventory"
  arn            = var.inventory_target_arn
  dead_letter_config { arn = aws_sqs_queue.dlq.arn }
  retry_policy {
    maximum_event_age_in_seconds = 3600
    maximum_retry_attempts       = 3
  }
}

resource "aws_cloudwatch_event_rule" "inventory_reserved" {
  name           = "${var.project}-inventory-reserved-${var.env}"
  event_bus_name = aws_cloudwatch_event_bus.orders.name
  event_pattern = jsonencode({
    source      = ["orderflow.inventory"]
    detail-type = ["InventoryReserved"]
  })
  tags = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_event_target" "notifier" {
  rule           = aws_cloudwatch_event_rule.inventory_reserved.name
  event_bus_name = aws_cloudwatch_event_bus.orders.name
  target_id      = "notifier"
  arn            = var.notifier_target_arn
  dead_letter_config { arn = aws_sqs_queue.dlq.arn }
  retry_policy {
    maximum_event_age_in_seconds = 3600
    maximum_retry_attempts       = 3
  }
}

# Out-of-stock is a terminal order state; the notifier sends the rejection and
# leaves the order REJECTED.
resource "aws_cloudwatch_event_rule" "inventory_rejected" {
  name           = "${var.project}-inventory-rejected-${var.env}"
  event_bus_name = aws_cloudwatch_event_bus.orders.name
  event_pattern = jsonencode({
    source      = ["orderflow.inventory"]
    detail-type = ["InventoryRejected"]
  })
  tags = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_event_target" "notifier_rejected" {
  rule           = aws_cloudwatch_event_rule.inventory_rejected.name
  event_bus_name = aws_cloudwatch_event_bus.orders.name
  target_id      = "notifier-rejected"
  arn            = var.notifier_target_arn
  dead_letter_config { arn = aws_sqs_queue.dlq.arn }
  retry_policy {
    maximum_event_age_in_seconds = 3600
    maximum_retry_attempts       = 3
  }
}

resource "aws_cloudwatch_event_archive" "orders" {
  name             = "${var.project}-orders-${var.env}"
  event_source_arn = aws_cloudwatch_event_bus.orders.arn
  retention_days   = 7
}
