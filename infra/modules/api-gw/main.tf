# Regional HTTP API in front of api-handler.
# Throttling here is the second layer after WAF rate rules.

resource "aws_apigatewayv2_api" "orders" {
  name          = "${var.project}-orders-${var.env}"
  protocol_type = "HTTP"
  tags          = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_apigatewayv2_integration" "handler" {
  api_id                 = aws_apigatewayv2_api.orders.id
  integration_type       = "AWS_PROXY"
  integration_uri        = var.handler_invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "post_orders" {
  api_id    = aws_apigatewayv2_api.orders.id
  route_key = "POST /orders"
  target    = "integrations/${aws_apigatewayv2_integration.handler.id}"
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/apigw/${var.project}-orders-${var.env}"
  retention_in_days = 14
  tags              = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.orders.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = var.throttle_burst
    throttling_rate_limit  = var.throttle_rate
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api.arn
    format          = "$context.requestId $context.status $context.responseLatency"
  }

  tags = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_lambda_permission" "from_api" {
  statement_id  = "AllowApiGw"
  action        = "lambda:InvokeFunction"
  function_name = var.handler_function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.orders.execution_arn}/*/*"
}
