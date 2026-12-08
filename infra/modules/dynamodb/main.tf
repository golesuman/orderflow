# DynamoDB single table for orders + idempotency (TTL).
# HA: on-demand multi-AZ, PITR. Perf: no hot-partition keys (ORDER#<ulid>).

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
  attribute {
    name = "gsi1pk"
    type = "S"
  }
  attribute {
    name = "gsi1sk"
    type = "S"
  }

  global_secondary_index {
    name            = "gsi1-status"
    hash_key        = "gsi1pk"
    range_key       = "gsi1sk"
    projection_type = "ALL"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  point_in_time_recovery { enabled = true }

  tags = merge(var.tags, { Project = var.project, Env = var.env })
}
