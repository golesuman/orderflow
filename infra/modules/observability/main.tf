# One dashboard + alarms proving the SLOs.

resource "aws_sns_topic" "alerts" {
  name = "${var.project}-${var.env}-alerts"
  tags = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_dashboard" "slo" {
  dashboard_name = "${var.project}-${var.env}-slo"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title = "API latency p95"
          metrics = [[
            "AWS/ApiGateway", "Latency", "ApiId", var.api_id,
            { stat = "p95" }
          ]]
          view = "timeSeries"
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title = "Lambda errors + throttles"
          metrics = flatten([for fn in var.function_names : [
            ["AWS/Lambda", "Errors", "FunctionName", fn],
            ["AWS/Lambda", "Throttles", "FunctionName", fn],
          ]])
          view = "timeSeries"
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title = "EventBridge matched vs failed"
          metrics = [
            ["AWS/Events", "MatchedEvents", "EventBusName", var.bus_name],
            ["AWS/Events", "FailedInvocations", "EventBusName", var.bus_name],
          ]
          view = "timeSeries"
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title = "DynamoDB throttles + latency"
          metrics = [
            ["AWS/DynamoDB", "ReadThrottleEvents", "TableName", var.table_name],
            ["AWS/DynamoDB", "WriteThrottleEvents", "TableName", var.table_name],
            ["AWS/DynamoDB", "SuccessfulRequestLatency", "TableName", var.table_name, { stat = "p95" }],
          ]
          view = "timeSeries"
        }
      },
    ]
  })
}

resource "aws_cloudwatch_metric_alarm" "api_5xx" {
  alarm_name          = "${var.project}-${var.env}-api-5xx"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "5XXError"
  namespace           = "AWS/ApiGateway"
  period              = 300
  statistic           = "Sum"
  threshold           = 1
  alarm_description   = "API Gateway 5xx responses"
  dimensions          = { ApiId = var.api_id }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  treat_missing_data  = "notBreaching"
  tags                = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_metric_alarm" "api_p95" {
  alarm_name          = "${var.project}-${var.env}-api-p95"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "Latency"
  namespace           = "AWS/ApiGateway"
  period              = 300
  extended_statistic  = "p95"
  threshold           = 0.5
  alarm_description   = "API p95 latency above 500ms"
  dimensions          = { ApiId = var.api_id }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  treat_missing_data  = "notBreaching"
  tags                = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_metric_alarm" "lambda_errors" {
  for_each            = toset(var.function_names)
  alarm_name          = "${each.value}-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "Lambda errors for ${each.value}"
  dimensions          = { FunctionName = each.value }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  treat_missing_data  = "notBreaching"
  tags                = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_metric_alarm" "lambda_throttles" {
  for_each            = toset(var.function_names)
  alarm_name          = "${each.value}-throttles"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "Throttles"
  namespace           = "AWS/Lambda"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "Lambda throttles for ${each.value}"
  dimensions          = { FunctionName = each.value }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  treat_missing_data  = "notBreaching"
  tags                = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_metric_alarm" "eventbridge_failed" {
  alarm_name          = "${var.project}-${var.env}-eventbridge-failed"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "FailedInvocations"
  namespace           = "AWS/Events"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "EventBridge failed invocations"
  dimensions          = { EventBusName = var.bus_name }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  treat_missing_data  = "notBreaching"
  tags                = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_metric_alarm" "ddb_throttles" {
  for_each = {
    read  = "ReadThrottleEvents"
    write = "WriteThrottleEvents"
  }
  alarm_name          = "${var.project}-${var.env}-ddb-${each.key}-throttles"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = each.value
  namespace           = "AWS/DynamoDB"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "DynamoDB ${each.key} throttles"
  dimensions          = { TableName = var.table_name }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  treat_missing_data  = "notBreaching"
  tags                = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudwatch_metric_alarm" "dlq_depth" {
  alarm_name          = "${var.project}-${var.env}-dlq-depth"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "Events landing on DLQ — check redrive"
  dimensions          = { QueueName = element(split(":", var.dlq_arn), 5) }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  treat_missing_data  = "notBreaching"
  tags                = merge(var.tags, { Project = var.project, Env = var.env })
}
