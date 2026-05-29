variable "service_names"  { type = list(string) }
variable "kms_key_arn"    { type = string }
variable "replicate_to_regions" {
  type    = list(string)
  default = []
}
variable "tags" {
  type    = map(string)
  default = {}
}
