variable "cluster_name"  { type = string }
variable "kubernetes_version" { type = string  default = "1.29" }
variable "vpc_id"        { type = string }
variable "private_subnet_ids" { type = list(string) }

variable "node_groups" {
  description = "Map of node group config (ITDS §3.2)"
  type = map(object({
    instance_types = list(string)
    capacity_type  = string                  # ON_DEMAND | SPOT
    ami_type       = string                  # AL2_x86_64 | BOTTLEROCKET_x86_64 | etc.
    subnet_ids     = list(string)
    min_size       = number
    desired_size   = number
    max_size       = number
    labels         = map(string)
    taints         = list(object({ key = string, value = string, effect = string }))
  }))
}

variable "tags" {
  type    = map(string)
  default = {}
}
