variable "region"        { type = string  default = "ap-south-1" }
variable "environment"   { type = string  default = "prod" }
variable "cluster_name"  { type = string  default = "eks-platform-prod" }

variable "email_subscribers"  { type = list(string)  default = [] }
variable "pagerduty_endpoint" { type = string  default = ""  sensitive = true }

variable "secondary_region" {
  description = "DynamoDB Global Tables replica + ECR replication destination"
  type        = string
  default     = "eu-west-1"
}

variable "cognito_user_pool_id" { type = string  default = "" }
variable "cognito_audiences"    { type = list(string)  default = [] }

variable "waf_web_acl_arn" {
  description = "Pre-existing AWS Firewall Manager web ACL to attach to API Gateway"
  type        = string
  default     = ""
}

variable "alb_listener_arn" {
  description = "ALB HTTPS listener ARN that fronts the NGINX Ingress Controller. Set after first cluster bootstrap."
  type        = string
  default     = ""
}
