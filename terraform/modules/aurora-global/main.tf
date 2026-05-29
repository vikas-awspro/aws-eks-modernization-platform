################################################################################
# Aurora PostgreSQL Global Database (ITDS §4.1).
#
# Module is called twice from the root:
#   - in primary region with `is_primary = true` (creates the global cluster + writer)
#   - in secondary region with `is_primary = false` (joins the global cluster as reader)
################################################################################

# Global cluster handle — created once, in the primary region's apply.
resource "aws_rds_global_cluster" "this" {
  count                     = var.is_primary ? 1 : 0
  global_cluster_identifier = var.global_cluster_id
  engine                    = "aurora-postgresql"
  engine_version            = var.engine_version
  database_name             = var.database_name
  storage_encrypted         = true
}

# The primary regional cluster creates the schema; the secondary joins later.
resource "aws_rds_cluster" "this" {
  cluster_identifier      = "${var.global_cluster_id}-${var.region}"
  engine                  = "aurora-postgresql"
  engine_version          = var.engine_version
  database_name           = var.is_primary ? var.database_name : null
  master_username         = var.is_primary ? var.master_username : null
  manage_master_user_password = var.is_primary ? true : null
  master_user_secret_kms_key_id = var.is_primary ? var.kms_key_arn : null

  db_subnet_group_name    = var.db_subnet_group_name
  vpc_security_group_ids  = var.security_group_ids
  storage_encrypted       = true
  kms_key_id              = var.kms_key_arn
  deletion_protection     = var.deletion_protection
  backup_retention_period = 35
  preferred_backup_window = "01:00-02:00"
  enabled_cloudwatch_logs_exports = ["postgresql"]
  iam_database_authentication_enabled = true

  global_cluster_identifier = var.is_primary ? aws_rds_global_cluster.this[0].id : var.global_cluster_identifier_existing
  storage_type             = "aurora-iopt1"     # I/O-Optimised (ITDS §4.1)

  skip_final_snapshot       = !var.deletion_protection
  final_snapshot_identifier = "${var.global_cluster_id}-${var.region}-final"

  lifecycle {
    ignore_changes = [
      replication_source_identifier, global_cluster_identifier,
      master_password, final_snapshot_identifier,
    ]
  }

  tags = merge(var.tags, { Role = var.is_primary ? "writer" : "reader" })
}

resource "aws_rds_cluster_instance" "writer" {
  count               = var.is_primary ? 1 : 0
  cluster_identifier  = aws_rds_cluster.this.id
  identifier          = "${var.global_cluster_id}-${var.region}-writer"
  instance_class      = var.writer_instance_class
  engine              = aws_rds_cluster.this.engine
  engine_version      = aws_rds_cluster.this.engine_version
  performance_insights_enabled    = true
  performance_insights_kms_key_id = var.kms_key_arn
  monitoring_interval = 60
  monitoring_role_arn = var.rds_monitoring_role_arn
  promotion_tier      = 0
  tags                = var.tags
}

resource "aws_rds_cluster_instance" "readers" {
  count               = var.reader_count
  cluster_identifier  = aws_rds_cluster.this.id
  identifier          = "${var.global_cluster_id}-${var.region}-reader-${count.index + 1}"
  instance_class      = var.reader_instance_class
  engine              = aws_rds_cluster.this.engine
  engine_version      = aws_rds_cluster.this.engine_version
  performance_insights_enabled = true
  monitoring_interval = 60
  monitoring_role_arn = var.rds_monitoring_role_arn
  promotion_tier      = count.index + 1
  tags                = var.tags
}

############################
# RDS Proxy for connection pooling (ITDS §4.1)
############################

resource "aws_db_proxy" "this" {
  name                   = "${var.global_cluster_id}-${var.region}-proxy"
  engine_family          = "POSTGRESQL"
  idle_client_timeout    = 1800
  require_tls            = true
  role_arn               = var.rds_proxy_role_arn
  vpc_security_group_ids = var.security_group_ids
  vpc_subnet_ids         = var.proxy_subnet_ids

  auth {
    auth_scheme = "SECRETS"
    iam_auth    = "DISABLED"
    secret_arn  = var.is_primary ? aws_rds_cluster.this.master_user_secret[0].secret_arn : var.master_secret_arn
  }
  tags = var.tags
}

resource "aws_db_proxy_default_target_group" "this" {
  db_proxy_name = aws_db_proxy.this.name
  connection_pool_config {
    max_connections_percent = 90
    connection_borrow_timeout = 120
  }
}

resource "aws_db_proxy_target" "this" {
  db_cluster_identifier = aws_rds_cluster.this.id
  db_proxy_name         = aws_db_proxy.this.name
  target_group_name     = aws_db_proxy_default_target_group.this.name
}
