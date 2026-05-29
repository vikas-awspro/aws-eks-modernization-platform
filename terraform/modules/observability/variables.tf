variable "environment"   { type = string }
variable "region"        { type = string }
variable "cluster_name"  { type = string }
variable "kms_key_arn"   { type = string }

variable "api_gateway_id"    { type = string  default = "" }
variable "aurora_cluster_id" { type = string  default = "" }

variable "email_subscribers"  { type = list(string)  default = [] }
variable "pagerduty_endpoint" { type = string  default = ""  sensitive = true }

variable "tags" {
  type    = map(string)
  default = {}
}
