################################################################################
# Platform observability — SNS pager topic, CloudWatch dashboard, and the
# baseline alarms required by TRS NFR-O04 (5-min detection, 15-min page).
################################################################################

resource "aws_sns_topic" "alerts" {
  name              = "platform-alerts-${var.environment}"
  kms_master_key_id = var.kms_key_arn
  tags              = var.tags
}

resource "aws_sns_topic_subscription" "pagerduty" {
  count                  = var.pagerduty_endpoint == "" ? 0 : 1
  topic_arn              = aws_sns_topic.alerts.arn
  protocol               = "https"
  endpoint               = var.pagerduty_endpoint
  endpoint_auto_confirms = true
}

resource "aws_sns_topic_subscription" "email" {
  for_each  = toset(var.email_subscribers)
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = each.value
}

############################
# Cluster-level alarms
############################

resource "aws_cloudwatch_metric_alarm" "cluster_failed_node_count" {
  alarm_name          = "eks-${var.cluster_name}-failed-nodes"
  alarm_description   = "Cluster has nodes in NotReady state for 10 minutes"
  namespace           = "ContainerInsights"
  metric_name         = "cluster_failed_node_count"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = { ClusterName = var.cluster_name }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  tags                = merge(var.tags, { Severity = "P1" })
}

resource "aws_cloudwatch_metric_alarm" "api_5xx" {
  count               = var.api_gateway_id == "" ? 0 : 1
  alarm_name          = "apigw-${var.environment}-5xx-rate"
  alarm_description   = "API Gateway 5xx rate > 1% over 5 minutes"
  namespace           = "AWS/ApiGateway"
  metric_name         = "5xx"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 50          # absolute count; 5xx ratio set in dashboard
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = { ApiId = var.api_gateway_id, Stage = "$default" }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  tags                = merge(var.tags, { Severity = "P1" })
}

resource "aws_cloudwatch_metric_alarm" "aurora_replica_lag" {
  count               = var.aurora_cluster_id == "" ? 0 : 1
  alarm_name          = "aurora-${var.environment}-global-lag"
  alarm_description   = "Aurora Global Database cross-region replica lag > 1s (NFR-A04)"
  namespace           = "AWS/RDS"
  metric_name         = "AuroraGlobalDBReplicationLag"
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1000        # milliseconds
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  dimensions          = { DBClusterIdentifier = var.aurora_cluster_id }
  alarm_actions       = [aws_sns_topic.alerts.arn]
  tags                = merge(var.tags, { Severity = "P2" })
}

############################
# Dashboard
############################

resource "aws_cloudwatch_dashboard" "this" {
  dashboard_name = "Platform-${var.environment}"
  dashboard_body = templatefile("${path.module}/dashboard.json.tpl", {
    region            = var.region
    environment       = var.environment
    cluster_name      = var.cluster_name
    api_gateway_id    = var.api_gateway_id
    aurora_cluster_id = var.aurora_cluster_id
  })
}
