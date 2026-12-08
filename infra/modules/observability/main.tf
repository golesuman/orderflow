# One dashboard + alarms proving the SLOs.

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
  tags                = merge(var.tags, { Project = var.project, Env = var.env })
}
