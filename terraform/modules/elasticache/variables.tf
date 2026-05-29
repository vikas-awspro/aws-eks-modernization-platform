variable "name"               { type = string }
variable "environment"        { type = string }
variable "subnet_ids"         { type = list(string) }
variable "security_group_ids" { type = list(string) }
variable "kms_key_arn"        { type = string }

variable "node_type"          { type = string  default = "cache.r7g.large" }
variable "shard_count"        { type = number  default = 3 }
variable "replicas_per_shard" { type = number  default = 2 }

variable "tags" {
  type    = map(string)
  default = {}
}
