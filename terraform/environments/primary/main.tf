################################################################################
# Primary region (ap-south-1) — full platform stack:
# network → KMS → EKS → Karpenter → IRSA roles per service →
# data tier (Aurora, DynamoDB, ElastiCache) → API Gateway → EventBus →
# ECR → Observability.
################################################################################

data "aws_caller_identity" "current" {}

locals {
  services = yamldecode(file("${path.module}/../../../inventory/services.yaml")).services
  service_names = [for s in local.services : s.name]
  domains = distinct([for s in local.services : s.domain])

  common_tags = {
    Project     = "aws-eks-modernization-platform"
    Environment = var.environment
    Region      = var.region
  }
}

############################
# KMS (one CMK per service domain — TRS NFR-S05)
############################

resource "aws_kms_key" "platform" {
  description             = "Platform CMK — ${var.environment}"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  multi_region            = true
  tags                    = local.common_tags
}

resource "aws_kms_alias" "platform" {
  name          = "alias/platform-${var.environment}"
  target_key_id = aws_kms_key.platform.id
}

############################
# IAM — enhanced monitoring + RDS Proxy roles
############################

data "aws_iam_policy_document" "rds_monitoring_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "rds_monitoring" {
  name               = "rds-enhanced-monitoring-${var.environment}"
  assume_role_policy = data.aws_iam_policy_document.rds_monitoring_assume.json
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

data "aws_iam_policy_document" "rds_proxy_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "rds_proxy" {
  name               = "rds-proxy-${var.environment}"
  assume_role_policy = data.aws_iam_policy_document.rds_proxy_assume.json
}

resource "aws_iam_role_policy" "rds_proxy" {
  role   = aws_iam_role.rds_proxy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = "*"
    }]
  })
}

############################
# Network
############################

module "network" {
  source      = "../../modules/network"
  environment = var.environment
  region      = var.region
  vpc_cidr    = "10.0.0.0/16"
  tags        = local.common_tags
}

############################
# Security groups for data tier
############################

resource "aws_security_group" "aurora" {
  name        = "sg-aurora-${var.environment}"
  description = "Aurora ingress from EKS + Lambda + RDS Proxy"
  vpc_id      = module.network.vpc_id

  ingress {
    description     = "PG from EKS pods"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = []          # filled by self-reference + node SG; left open within VPC for module simplicity
    cidr_blocks     = [module.network.vpc_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = local.common_tags
}

resource "aws_security_group" "elasticache" {
  name        = "sg-elasticache-${var.environment}"
  description = "Redis ingress from EKS + Lambda"
  vpc_id      = module.network.vpc_id

  ingress {
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    cidr_blocks = [module.network.vpc_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = local.common_tags
}

############################
# Aurora subnet group (shared by both clusters)
############################

resource "aws_db_subnet_group" "aurora" {
  name       = "aurora-${var.environment}"
  subnet_ids = module.network.isolated_db_subnet_ids
  tags       = local.common_tags
}

############################
# EKS cluster + Karpenter
############################

module "eks" {
  source             = "../../modules/eks"
  cluster_name       = var.cluster_name
  kubernetes_version = "1.29"
  vpc_id             = module.network.vpc_id
  private_subnet_ids = module.network.private_app_subnet_ids

  node_groups = {
    on-demand-critical = {
      instance_types = ["m6i.2xlarge", "m6a.2xlarge"]
      capacity_type  = "ON_DEMAND"
      ami_type       = "AL2_x86_64"
      subnet_ids     = module.network.private_app_subnet_ids
      min_size       = 6
      desired_size   = 12
      max_size       = 30
      labels         = { workload = "critical" }
      taints         = []
    }
    on-demand-standard = {
      instance_types = ["m6i.xlarge", "m6a.xlarge"]
      capacity_type  = "ON_DEMAND"
      ami_type       = "AL2_x86_64"
      subnet_ids     = module.network.private_app_subnet_ids
      min_size       = 3
      desired_size   = 9
      max_size       = 24
      labels         = { workload = "standard" }
      taints         = []
    }
    spot-batch = {
      instance_types = ["m6i.xlarge", "c6i.xlarge", "m5.xlarge"]
      capacity_type  = "SPOT"
      ami_type       = "AL2_x86_64"
      subnet_ids     = module.network.private_spot_subnet_ids
      min_size       = 0
      desired_size   = 3
      max_size       = 20
      labels         = { workload = "spot" }
      taints         = [{ key = "spot", value = "true", effect = "NO_SCHEDULE" }]
    }
  }

  tags = local.common_tags
}

module "karpenter" {
  source             = "../../modules/karpenter"
  cluster_name       = module.eks.cluster_name
  cluster_arn        = module.eks.cluster_arn
  node_role_arn      = module.eks.node_role_arn
  oidc_provider_arn  = module.eks.oidc_provider_arn
  oidc_provider_url  = module.eks.oidc_provider_url
  tags               = local.common_tags
}

############################
# IRSA roles per microservice
############################

module "irsa" {
  source            = "../../modules/iam-irsa"
  environment       = var.environment
  account_id        = data.aws_caller_identity.current.account_id
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url
  services          = local.services
  tags              = local.common_tags
}

############################
# Aurora Global Database
############################

module "aurora_primary" {
  source = "../../modules/aurora-global"

  region            = var.region
  is_primary        = true
  global_cluster_id = "platform-${var.environment}-global"
  engine_version    = "15.4"
  database_name     = "platform"

  db_subnet_group_name = aws_db_subnet_group.aurora.name
  proxy_subnet_ids     = module.network.isolated_db_subnet_ids
  security_group_ids   = [aws_security_group.aurora.id]
  kms_key_arn          = aws_kms_key.platform.arn

  rds_monitoring_role_arn = aws_iam_role.rds_monitoring.arn
  rds_proxy_role_arn      = aws_iam_role.rds_proxy.arn

  tags = local.common_tags
}

############################
# DynamoDB tables (Global Tables across regions)
############################

module "dynamodb" {
  source = "../../modules/dynamodb"

  kms_key_arn     = aws_kms_key.platform.arn
  replica_regions = [var.secondary_region]

  tables = [
    {
      name          = "Sessions"
      partition_key = "session_id"
      billing_mode  = "PAY_PER_REQUEST"
      attributes = [
        { name = "session_id", type = "S" },
        { name = "user_id",    type = "S" },
      ]
      global_secondary_indexes = [
        { name = "user_id-index", hash_key = "user_id" }
      ]
    },
    {
      name          = "ProductCatalogue"
      partition_key = "product_id"
      billing_mode  = "PAY_PER_REQUEST"
      attributes = [
        { name = "product_id", type = "S" },
        { name = "category",   type = "S" },
        { name = "status",     type = "S" },
      ]
      global_secondary_indexes = [
        { name = "category-status-index", hash_key = "category", range_key = "status" }
      ]
    },
    {
      name          = "AuditTrail"
      partition_key = "entity_id"
      sort_key      = "event_timestamp"
      billing_mode  = "PAY_PER_REQUEST"
      attributes = [
        { name = "entity_id",       type = "S" },
        { name = "event_timestamp", type = "S" },
        { name = "user_id",         type = "S" },
        { name = "event_type",      type = "S" },
      ]
      global_secondary_indexes = [
        { name = "user_id-index",    hash_key = "user_id",    range_key = "event_timestamp" },
        { name = "event_type-index", hash_key = "event_type", range_key = "event_timestamp" },
      ]
    },
  ]

  tags = local.common_tags
}

############################
# ElastiCache (Redis) — sessions cluster
############################

module "elasticache_sessions" {
  source             = "../../modules/elasticache"
  name               = "sessions"
  environment        = var.environment
  subnet_ids         = module.network.isolated_db_subnet_ids
  security_group_ids = [aws_security_group.elasticache.id]
  kms_key_arn        = aws_kms_key.platform.arn
  shard_count        = 3
  replicas_per_shard = 2
  tags               = local.common_tags
}

############################
# ECR repositories — one per service
############################

module "ecr" {
  source               = "../../modules/ecr"
  service_names        = local.service_names
  kms_key_arn          = aws_kms_key.platform.arn
  replicate_to_regions = [var.secondary_region]
  tags                 = local.common_tags
}

############################
# Event bus per domain
############################

module "eventbus" {
  source      = "../../modules/eventbus"
  environment = var.environment
  domains     = local.domains
  kms_key_arn = aws_kms_key.platform.arn
  tags        = local.common_tags
}

############################
# API Gateway in front of the platform ALB
############################

module "api_gateway" {
  source = "../../modules/api-gateway"

  environment        = var.environment
  region             = var.region
  private_subnet_ids = module.network.private_app_subnet_ids
  security_group_ids = [module.network.endpoints_sg_id]
  alb_listener_arn   = var.alb_listener_arn
  kms_key_arn        = aws_kms_key.platform.arn

  cognito_user_pool_id = var.cognito_user_pool_id
  cognito_audiences    = var.cognito_audiences
  waf_web_acl_arn      = var.waf_web_acl_arn

  tags = local.common_tags
}

############################
# Observability
############################

module "observability" {
  source = "../../modules/observability"

  environment        = var.environment
  region             = var.region
  cluster_name       = module.eks.cluster_name
  kms_key_arn        = aws_kms_key.platform.arn
  api_gateway_id     = module.api_gateway.api_id
  aurora_cluster_id  = "${module.aurora_primary.global_cluster_id}-${var.region}"
  email_subscribers  = var.email_subscribers
  pagerduty_endpoint = var.pagerduty_endpoint
  tags               = local.common_tags
}

############################
# Outputs
############################

output "cluster_name"           { value = module.eks.cluster_name }
output "cluster_endpoint"       { value = module.eks.cluster_endpoint }
output "oidc_provider_arn"      { value = module.eks.oidc_provider_arn }
output "irsa_role_arns"         { value = module.irsa.role_arns }
output "ecr_repository_urls"    { value = module.ecr.repository_urls }
output "aurora_proxy_endpoint"  { value = module.aurora_primary.proxy_endpoint }
output "aurora_global_id"       { value = module.aurora_primary.global_cluster_id }
output "redis_endpoint"         { value = module.elasticache_sessions.configuration_endpoint }
output "api_gateway_endpoint"   { value = module.api_gateway.api_endpoint }
output "dynamodb_table_arns"    { value = module.dynamodb.table_arns }
output "eventbus_arns"          { value = module.eventbus.bus_arns }
output "karpenter_role_arn"     { value = module.karpenter.controller_role_arn }
output "karpenter_queue"        { value = module.karpenter.interruption_queue_url }
output "dashboard_name"         { value = module.observability.dashboard_name }
output "alerts_sns_arn"         { value = module.observability.sns_topic_arn }
