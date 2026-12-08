# Generic Lambda: zip from versioned S3 (tag-pinned), ARM64, no VPC.
# Secrets: module optionally creates the *container*; value set out-of-band.
# The function receives the secret ARN as env and resolves at runtime.

# e.g. api-handler
# e.g. lambdas/api-handler/v20261208.abc1234.zip
locals {
  fn = "${var.project}-${var.name}-${var.env}"
}

resource "aws_iam_role" "fn" {
  name = local.fn
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole", Effect = "Allow",
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
  tags = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_iam_role_policy_attachment" "basic" {
  role       = aws_iam_role.fn.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "data" {
  name = "${local.fn}-data"
  role = aws_iam_role.fn.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      var.table_arn != "" ? [{
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Query"]
        Resource = [var.table_arn, "${var.table_arn}/index/*"]
      }] : [],
      var.bus_arn != "" ? [{
        Effect   = "Allow"
        Action   = ["events:PutEvents"]
        Resource = [var.bus_arn]
      }] : [],
      var.create_secret ? [{
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [aws_secretsmanager_secret.config[0].arn]
      }] : []
    )
  })
}

# Secret *container* only — value set out-of-band, never in state/plan.
resource "aws_secretsmanager_secret" "config" {
  count                   = var.create_secret ? 1 : 0
  name                    = "${var.project}/${var.env}/${var.name}-${var.secret_name_suffix}"
  recovery_window_in_days = 7
  tags                    = merge(var.tags, { Project = var.project, Env = var.env })
  lifecycle { ignore_changes = [description] }
}

resource "aws_cloudwatch_log_group" "fn" {
  name              = "/aws/lambda/${local.fn}"
  retention_in_days = 14
  tags              = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_lambda_function" "fn" {
  function_name                  = local.fn
  role                           = aws_iam_role.fn.arn
  runtime                        = "python3.12"
  architectures                  = ["arm64"]
  handler                        = var.handler
  memory_size                    = var.memory_mb
  timeout                        = var.timeout_s
  s3_bucket                      = var.s3_bucket
  s3_key                         = var.s3_key
  s3_object_version              = var.s3_object_version
  source_code_hash               = var.source_code_hash != "" ? var.source_code_hash : null
  reserved_concurrent_executions = var.reserved_concurrency

  environment {
    variables = merge(
      var.env_vars,
      var.create_secret ? { "${upper(var.secret_name_suffix)}_SECRET_ARN" = aws_secretsmanager_secret.config[0].arn } : {}
    )
  }

  tracing_config { mode = "PassThrough" }
  tags       = merge(var.tags, { Project = var.project, Env = var.env })
  depends_on = [aws_cloudwatch_log_group.fn]
}

resource "aws_lambda_permission" "from_bus" {
  count         = var.allow_eventbridge_invoke ? 1 : 0
  statement_id  = "AllowEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.fn.function_name
  principal     = "events.amazonaws.com"
  source_arn    = var.bus_arn
}
