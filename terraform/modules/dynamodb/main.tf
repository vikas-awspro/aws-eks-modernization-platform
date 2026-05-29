################################################################################
# DynamoDB tables driven by var.tables (ITDS §4.2). Global Tables enabled
# when var.replica_regions is non-empty.
################################################################################

resource "aws_dynamodb_table" "this" {
  for_each = { for t in var.tables : t.name => t }

  name             = each.value.name
  billing_mode     = each.value.billing_mode             # PAY_PER_REQUEST | PROVISIONED
  hash_key         = each.value.partition_key
  range_key        = lookup(each.value, "sort_key", null)
  stream_enabled   = lookup(each.value, "stream_enabled", true)
  stream_view_type = lookup(each.value, "stream_view_type", "NEW_AND_OLD_IMAGES")

  read_capacity  = each.value.billing_mode == "PROVISIONED" ? lookup(each.value, "read_capacity", 5) : null
  write_capacity = each.value.billing_mode == "PROVISIONED" ? lookup(each.value, "write_capacity", 5) : null

  dynamic "attribute" {
    for_each = each.value.attributes
    content {
      name = attribute.value.name
      type = attribute.value.type
    }
  }

  dynamic "global_secondary_index" {
    for_each = lookup(each.value, "global_secondary_indexes", [])
    content {
      name            = global_secondary_index.value.name
      hash_key        = global_secondary_index.value.hash_key
      range_key       = lookup(global_secondary_index.value, "range_key", null)
      projection_type = lookup(global_secondary_index.value, "projection_type", "ALL")
    }
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = var.kms_key_arn
  }

  point_in_time_recovery { enabled = true }

  # Replica regions configure Global Tables (multi-region).
  dynamic "replica" {
    for_each = var.replica_regions
    content {
      region_name = replica.value
      kms_key_arn = var.kms_key_arn
    }
  }

  tags = merge(var.tags, { Table = each.value.name })

  lifecycle { ignore_changes = [read_capacity, write_capacity] }
}
