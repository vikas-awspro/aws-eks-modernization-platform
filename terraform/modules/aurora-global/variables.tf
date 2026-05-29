variable "region"            { type = string }
variable "is_primary"        { type = bool }
variable "global_cluster_id" { type = string }
variable "global_cluster_identifier_existing" {
  description = "Set on the secondary apply — references the global cluster created by the primary."
  type        = string
  default     = ""
}

variable "engine_version"   { type = string  default = "15.4" }
variable "database_name"    { type = string }
variable "master_username"  { type = string  default = "dbadmin" }

variable "db_subnet_group_name" { type = string }
variable "proxy_subnet_ids"     { type = list(string) }
variable "security_group_ids"   { type = list(string) }
variable "kms_key_arn"          { type = string }

variable "writer_instance_class" { type = string  default = "db.r6g.2xlarge" }
variable "reader_instance_class" { type = string  default = "db.r6g.xlarge"  }
variable "reader_count"          { type = number  default = 2 }

variable "rds_monitoring_role_arn" { type = string }
variable "rds_proxy_role_arn"      { type = string }
variable "master_secret_arn" {
  description = "Required on the secondary apply (primary writes the master secret)."
  type        = string
  default     = ""
}

variable "deletion_protection" { type = bool  default = true }
variable "tags" {
  type    = map(string)
  default = {}
}
