output "dashboard_name" { value = aws_cloudwatch_dashboard.slo.dashboard_name }
output "alarm_topic_arn" { value = aws_sns_topic.alerts.arn }
