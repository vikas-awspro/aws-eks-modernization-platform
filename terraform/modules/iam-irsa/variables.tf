variable "environment"        { type = string }
variable "account_id"         { type = string }
variable "oidc_provider_arn"  { type = string }
variable "oidc_provider_url"  { type = string }
variable "services"           { type = any  }   # parsed inventory/services.yaml
variable "tags" {
  type    = map(string)
  default = {}
}
