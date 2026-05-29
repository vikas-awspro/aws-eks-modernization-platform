output "bus_arns" { value = { for k, b in aws_cloudwatch_event_bus.this : k => b.arn } }
output "dlq_arns" { value = { for k, q in aws_sqs_queue.dlq          : k => q.arn } }
