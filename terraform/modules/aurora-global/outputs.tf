output "global_cluster_id"     { value = var.is_primary ? aws_rds_global_cluster.this[0].id : var.global_cluster_identifier_existing }
output "cluster_endpoint"      { value = aws_rds_cluster.this.endpoint }
output "cluster_reader_endpoint" { value = aws_rds_cluster.this.reader_endpoint }
output "proxy_endpoint"        { value = aws_db_proxy.this.endpoint }
output "master_secret_arn"     { value = var.is_primary ? aws_rds_cluster.this.master_user_secret[0].secret_arn : null }
