output "bus_name" { value = aws_cloudwatch_event_bus.orders.name }
output "bus_arn" { value = aws_cloudwatch_event_bus.orders.arn }
output "dlq_url" { value = aws_sqs_queue.dlq.url }
output "dlq_arn" { value = aws_sqs_queue.dlq.arn }
