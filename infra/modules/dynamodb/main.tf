# DynamoDB single table for orders + idempotency (TTL) + catalog/stock.
# HA: on-demand multi-AZ, PITR. Perf: no hot-partition keys (ORDER#<uuid>).
# Streams feed the event publisher: an order write cannot be persisted without
# its OrderPlaced event being retried.
#
# There is deliberately no status GSI: the old STATUS#<state> index was a single
# hot partition and was never read. Add a CUSTOMER#<id> GSI when the order-history
# read path exists.

resource "aws_dynamodb_table" "orders" {
  name         = "${var.project}-orders-${var.env}"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  range_key    = "sk"

  attribute {
    name = "pk"
    type = "S"
  }

  attribute {
    name = "sk"
    type = "S"
  }

  stream_enabled   = true
  stream_view_type = "NEW_IMAGE"

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  point_in_time_recovery { enabled = true }

  tags = merge(var.tags, { Project = var.project, Env = var.env })
}
