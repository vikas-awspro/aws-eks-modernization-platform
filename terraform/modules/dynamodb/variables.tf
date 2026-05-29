variable "tables"          { type = any }
variable "kms_key_arn"     { type = string }
variable "replica_regions" {
  type    = list(string)
  default = []
}
variable "tags" {
  type    = map(string)
  default = {}
}
