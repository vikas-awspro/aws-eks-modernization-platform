################################################################################
# Secondary region (eu-west-1) — DR.
# Provisions the network + EKS + Aurora reader cluster + ElastiCache replica.
# DynamoDB Global Tables replicas are created by the primary's apply.
################################################################################

data "aws_caller_identity" "current" {}

locals {
  services = yamldecode(file("${path.module}/../../../inventory/services.yaml")).services
  common_tags = {
    Project     = "aws-eks-modernization-platform"
    Environment = var.environment
    Region      = var.region
    Role        = "secondary-dr"
  }
}

resource "aws_kms_key" "platform" {
  description             = "Platform CMK — ${var.region} (DR)"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  tags                    = local.common_tags
}

resource "aws_kms_alias" "platform" {
  name          = "alias/platform-${var.environment}-dr"
  target_key_id = aws_kms_key.platform.id
}

data "aws_iam_policy_document" "rds_monitoring_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals { type = "Service" identifiers = ["monitoring.rds.amazonaws.com"] }
  }
}

resource "aws_iam_role" "rds_monitoring" {
  name               = "rds-enhanced-monitoring-${var.environment}-dr"
  assume_role_policy = data.aws_iam_policy_document.rds_monitoring_assume.json
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

data "aws_iam_policy_document" "rds_proxy_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals { type = "Service" identifiers = ["rds.amazonaws.com"] }
  }
}

resource "aws_iam_role" "rds_proxy" {
  name               = "rds-proxy-${var.environment}-dr"
  assume_role_policy = data.aws_iam_policy_document.rds_proxy_assume.json
}

resource "aws_iam_role_policy" "rds_proxy" {
  role   = aws_iam_role.rds_proxy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = "*" }]
  })
}

############################
# Network
############################

module "network" {
  source      = "../../modules/network"
  environment = "${var.environment}-dr"
  region      = var.region
  vpc_cidr    = "10.1.0.0/16"
  tags        = local.common_tags
}

resource "aws_db_subnet_group" "aurora" {
  name       = "aurora-${var.environment}-dr"
  subnet_ids = module.network.isolated_db_subnet_ids
  tags       = local.common_tags
}

resource "aws_security_group" "aurora" {
  name   = "sg-aurora-${var.environment}-dr"
  vpc_id = module.network.vpc_id
  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [module.network.vpc_cidr]
  }
  egress { from_port = 0  to_port = 0  protocol = "-1"  cidr_blocks = ["0.0.0.0/0"] }
  tags = local.common_tags
}

resource "aws_security_group" "elasticache" {
  name   = "sg-elasticache-${var.environment}-dr"
  vpc_id = module.network.vpc_id
  ingress {
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    cidr_blocks = [module.network.vpc_cidr]
  }
  egress { from_port = 0  to_port = 0  protocol = "-1"  cidr_blocks = ["0.0.0.0/0"] }
  tags = local.common_tags
}

############################
# EKS — smaller capacity for DR
############################

module "eks" {
  source             = "../../modules/eks"
  cluster_name       = var.cluster_name
  kubernetes_version = "1.29"
  vpc_id             = module.network.vpc_id
  private_subnet_ids = module.network.private_app_subnet_ids

  node_groups = {
    on-demand-standard = {
      instance_types = ["m6i.xlarge", "m6a.xlarge"]
      capacity_type  = "ON_DEMAND"
      ami_type       = "AL2_x86_64"
      subnet_ids     = module.network.private_app_subnet_ids
      min_size       = 2
      desired_size   = 3
      max_size       = 24
      labels         = { workload = "standard" }
      taints         = []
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

module "irsa" {
  source            = "../../modules/iam-irsa"
  environment       = "${var.environment}-dr"
  account_id        = data.aws_caller_identity.current.account_id
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider_url = module.eks.oidc_provider_url
  services          = local.services
  tags              = local.common_tags
}

############################
# Aurora — joins the global cluster as reader
############################

module "aurora_secondary" {
  source = "../../modules/aurora-global"

  region            = var.region
  is_primary        = false
  global_cluster_id = "platform-${var.environment}-global"
  global_cluster_identifier_existing = data.terraform_remote_state.primary.outputs.aurora_global_id

  engine_version       = "15.4"
  database_name        = "platform"
  db_subnet_group_name = aws_db_subnet_group.aurora.name
  proxy_subnet_ids     = module.network.isolated_db_subnet_ids
  security_group_ids   = [aws_security_group.aurora.id]
  kms_key_arn          = aws_kms_key.platform.arn

  writer_instance_class = "db.r6g.xlarge"   # reader-only on DR side
  reader_count          = 1

  rds_monitoring_role_arn = aws_iam_role.rds_monitoring.arn
  rds_proxy_role_arn      = aws_iam_role.rds_proxy.arn

  # On failover this becomes the writer — until then it's a reader, no master secret of its own.
  master_secret_arn = ""

  tags = local.common_tags
}

############################
# ElastiCache replica
############################

module "elasticache_sessions" {
  source             = "../../modules/elasticache"
  name               = "sessions-dr"
  environment        = var.environment
  subnet_ids         = module.network.isolated_db_subnet_ids
  security_group_ids = [aws_security_group.elasticache.id]
  kms_key_arn        = aws_kms_key.platform.arn
  shard_count        = 1
  replicas_per_shard = 1
  tags               = local.common_tags
}

############################
# Observability — DR-specific dashboard
############################

module "observability" {
  source = "../../modules/observability"

  environment        = "${var.environment}-dr"
  region             = var.region
  cluster_name       = module.eks.cluster_name
  kms_key_arn        = aws_kms_key.platform.arn
  aurora_cluster_id  = "${module.aurora_secondary.global_cluster_id}-${var.region}"
  email_subscribers  = var.email_subscribers
  pagerduty_endpoint = var.pagerduty_endpoint
  tags               = local.common_tags
}

output "cluster_name"          { value = module.eks.cluster_name }
output "cluster_endpoint"      { value = module.eks.cluster_endpoint }
output "aurora_reader_endpoint" { value = module.aurora_secondary.cluster_reader_endpoint }
output "redis_endpoint"        { value = module.elasticache_sessions.configuration_endpoint }
output "dashboard_name"        { value = module.observability.dashboard_name }
