################################################################################
# Domain event bus per bounded domain (FR-06). Each bus also has a schema
# registry binding so producer/consumer contracts can be validated.
################################################################################

locals {
  domains = toset(var.domains)
}

resource "aws_cloudwatch_event_bus" "this" {
  for_each = local.domains
  name     = "${each.value}-${var.environment}"
  tags     = merge(var.tags, { Domain = each.value })
}

resource "aws_schemas_registry" "this" {
  for_each    = local.domains
  name        = "${each.value}-events-${var.environment}"
  description = "Domain events for ${each.value}"
  tags        = var.tags
}

# Archive every event for 90 days for replay during incidents.
resource "aws_cloudwatch_event_archive" "this" {
  for_each         = local.domains
  name             = "${each.value}-archive-${var.environment}"
  event_source_arn = aws_cloudwatch_event_bus.this[each.value].arn
  retention_days   = 90
  description      = "Replay archive for ${each.value} domain events"
}

# DLQ for failed deliveries — wired into rules by consuming services.
resource "aws_sqs_queue" "dlq" {
  for_each = local.domains
  name     = "${each.value}-events-dlq-${var.environment}"
  message_retention_seconds = 1209600   # 14 days
  kms_master_key_id         = var.kms_key_arn
  tags                      = merge(var.tags, { Domain = each.value })
}
