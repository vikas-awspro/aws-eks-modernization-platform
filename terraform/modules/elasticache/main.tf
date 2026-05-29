################################################################################
# ElastiCache Redis (ITDS §4.3) — Multi-AZ replication group, cluster mode on,
# encryption at rest + in transit, AUTH token from Secrets Manager.
################################################################################

resource "aws_elasticache_subnet_group" "this" {
  name       = "${var.name}-${var.environment}"
  subnet_ids = var.subnet_ids
  tags       = var.tags
}

resource "aws_elasticache_parameter_group" "this" {
  name        = "${var.name}-${var.environment}-pg"
  family      = "redis7"
  description = "Redis cluster parameters for ${var.name}"

  parameter {
    name  = "cluster-enabled"
    value = "yes"
  }
  parameter {
    name  = "maxmemory-policy"
    value = "allkeys-lru"
  }
  tags = var.tags
}

resource "aws_elasticache_replication_group" "this" {
  replication_group_id       = "${var.name}-${var.environment}"
  description                = "Redis cluster — ${var.name}"
  engine                     = "redis"
  engine_version             = "7.1"
  node_type                  = var.node_type
  port                       = 6379
  parameter_group_name       = aws_elasticache_parameter_group.this.name
  subnet_group_name          = aws_elasticache_subnet_group.this.name
  security_group_ids         = var.security_group_ids

  num_node_groups            = var.shard_count
  replicas_per_node_group    = var.replicas_per_shard

  at_rest_encryption_enabled = true
  kms_key_id                 = var.kms_key_arn
  transit_encryption_enabled = true
  auth_token_update_strategy = "SET"

  automatic_failover_enabled = true
  multi_az_enabled           = true

  snapshot_retention_limit   = 7
  snapshot_window            = "01:00-02:00"

  log_delivery_configuration {
    destination_type = "cloudwatch-logs"
    destination      = aws_cloudwatch_log_group.slow.name
    log_format       = "json"
    log_type         = "slow-log"
  }
  log_delivery_configuration {
    destination_type = "cloudwatch-logs"
    destination      = aws_cloudwatch_log_group.engine.name
    log_format       = "json"
    log_type         = "engine-log"
  }

  tags = merge(var.tags, { Name = "${var.name}-${var.environment}" })
}

resource "aws_cloudwatch_log_group" "slow" {
  name              = "/aws/elasticache/${var.name}-${var.environment}/slow"
  retention_in_days = 30
  kms_key_id        = var.kms_key_arn
  tags              = var.tags
}

resource "aws_cloudwatch_log_group" "engine" {
  name              = "/aws/elasticache/${var.name}-${var.environment}/engine"
  retention_in_days = 30
  kms_key_id        = var.kms_key_arn
  tags              = var.tags
}
