variable "region"       { type = string  default = "eu-west-1" }
variable "environment"  { type = string  default = "prod" }
variable "cluster_name" { type = string  default = "eks-platform-prod-dr" }

variable "email_subscribers"  { type = list(string)  default = [] }
variable "pagerduty_endpoint" { type = string  default = ""  sensitive = true }
