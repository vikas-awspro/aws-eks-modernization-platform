variable "environment" { type = string }
variable "domains" {
  type    = list(string)
  default = ["identity", "customer", "product", "payment", "fraud", "reporting", "platform"]
}
variable "kms_key_arn" { type = string }
variable "tags" {
  type    = map(string)
  default = {}
}
