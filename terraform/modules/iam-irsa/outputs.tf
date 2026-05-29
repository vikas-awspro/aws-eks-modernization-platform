output "role_arns" {
  description = "Map of service name => IRSA role ARN. Consumed by Helm values.yaml as serviceAccount.annotations[\"eks.amazonaws.com/role-arn\"]."
  value       = { for k, r in aws_iam_role.service : k => r.arn }
}

output "role_names" {
  value = { for k, r in aws_iam_role.service : k => r.name }
}
