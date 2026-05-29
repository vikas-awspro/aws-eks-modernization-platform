variable "environment"        { type = string }
variable "region"             { type = string }
variable "private_subnet_ids" { type = list(string) }
variable "security_group_ids" { type = list(string) }
variable "alb_listener_arn"   { type = string }
variable "kms_key_arn"        { type = string }

variable "throttle_burst"   { type = number  default = 5000 }
variable "throttle_rate"    { type = number  default = 10000 }
variable "allowed_origins"  { type = list(string)  default = ["*"] }

variable "cognito_user_pool_id" { type = string  default = "" }
variable "cognito_audiences"    { type = list(string)  default = [] }
variable "waf_web_acl_arn"      { type = string  default = "" }

variable "tags" {
  type    = map(string)
  default = {}
}
