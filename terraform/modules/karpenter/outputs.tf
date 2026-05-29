output "controller_role_arn" { value = aws_iam_role.controller.arn }
output "interruption_queue_url" { value = aws_sqs_queue.interruption.id }
output "interruption_queue_arn" { value = aws_sqs_queue.interruption.arn }
