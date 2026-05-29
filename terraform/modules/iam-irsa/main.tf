################################################################################
# IRSA — one IAM role per microservice, trust-scoped to the cluster's OIDC
# provider and the service's K8s ServiceAccount in its domain namespace.
#
# Policies derived from the inventory's `data_stores` field — a service that
# only touches DynamoDB will not get any S3 or SQS permissions.
################################################################################

locals {
  # Per-service inline policy statements, generated from data_stores entries.
  per_service_statements = {
    for s in var.services : s.name => concat(
      # Aurora / RDS — Secrets Manager read for password rotation
      [for ds in s.data_stores : {
        sid       = "AuroraSecret${replace(ds.name, "-", "")}"
        effect    = "Allow"
        actions   = ["secretsmanager:GetSecretValue"]
        resources = ["arn:aws:secretsmanager:*:${var.account_id}:secret:rds-aurora-${ds.name}-*"]
      } if ds.type == "aurora_pg"],

      # DynamoDB — table-scoped CRUD
      [for ds in s.data_stores : {
        sid       = "Dynamo${replace(ds.name, "-", "")}"
        effect    = "Allow"
        actions   = [
          "dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:Query", "dynamodb:Scan",
          "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:BatchWriteItem",
          "dynamodb:DescribeTable",
        ]
        resources = [
          "arn:aws:dynamodb:*:${var.account_id}:table/${ds.name}",
          "arn:aws:dynamodb:*:${var.account_id}:table/${ds.name}/index/*",
        ]
      } if ds.type == "dynamodb"],

      # S3 — bucket-scoped read/write (limit by prefix where possible via per-bucket policy)
      [for ds in s.data_stores : {
        sid       = "S3${replace(ds.name, "-", "")}"
        effect    = "Allow"
        actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:ListBucket"]
        resources = [
          "arn:aws:s3:::${ds.name}-${var.environment}",
          "arn:aws:s3:::${ds.name}-${var.environment}/*",
        ]
      } if ds.type == "s3"],

      # SQS — queue-scoped send/receive/delete
      [for ds in s.data_stores : {
        sid       = "SQS${replace(ds.name, "-", "")}"
        effect    = "Allow"
        actions   = [
          "sqs:SendMessage", "sqs:ReceiveMessage", "sqs:DeleteMessage",
          "sqs:GetQueueAttributes", "sqs:GetQueueUrl", "sqs:ChangeMessageVisibility",
        ]
        resources = ["arn:aws:sqs:*:${var.account_id}:${ds.name}-${var.environment}"]
      } if ds.type == "sqs"],

      # EventBridge — put events to the domain bus
      [for ds in s.data_stores : {
        sid       = "Events${replace(ds.name, "-", "")}"
        effect    = "Allow"
        actions   = ["events:PutEvents"]
        resources = ["arn:aws:events:*:${var.account_id}:event-bus/${ds.name}-${var.environment}"]
      } if ds.type == "eventbridge"],

      # AppConfig — feature-flag reads
      [for ds in s.data_stores : {
        sid       = "AppConfig${replace(ds.name, "-", "")}"
        effect    = "Allow"
        actions   = ["appconfig:GetConfiguration", "appconfig:StartConfigurationSession", "appconfig:GetLatestConfiguration"]
        resources = ["*"]
      } if ds.type == "appconfig"],

      # OpenSearch + Redshift get a placeholder; secrets-manager read covers credentials
      [for ds in s.data_stores : {
        sid       = "DataAccessSecret${replace(ds.name, "-", "")}"
        effect    = "Allow"
        actions   = ["secretsmanager:GetSecretValue"]
        resources = ["arn:aws:secretsmanager:*:${var.account_id}:secret:${ds.type}-${ds.name}-*"]
      } if contains(["opensearch", "redshift", "elasticache_redis"], ds.type)],

      # Per-service runtime secrets explicitly listed in inventory.secrets
      length(s.secrets) > 0 ? [{
        sid       = "RuntimeSecrets"
        effect    = "Allow"
        actions   = ["secretsmanager:GetSecretValue"]
        resources = [for sec in s.secrets : "arn:aws:secretsmanager:*:${var.account_id}:secret:${sec}-*"]
      }] : [],

      # Common to every pod: structured logs, X-Ray traces, custom metrics.
      [{
        sid       = "Observability"
        effect    = "Allow"
        actions   = [
          "logs:CreateLogStream", "logs:PutLogEvents",
          "xray:PutTraceSegments", "xray:PutTelemetryRecords",
          "cloudwatch:PutMetricData",
        ]
        resources = ["*"]
      }],
    )
  }
}

############################
# One IAM role per service
############################

data "aws_iam_policy_document" "trust" {
  for_each = { for s in var.services : s.name => s }

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.oidc_provider_arn]
    }
    # Trust scoped to a specific K8s ServiceAccount in the domain namespace.
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_provider_url}:sub"
      values   = ["system:serviceaccount:${each.value.domain}:${each.value.name}"]
    }
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_provider_url}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "service" {
  for_each = { for s in var.services : s.name => s }

  name               = "irsa-${each.value.name}-${var.environment}"
  assume_role_policy = data.aws_iam_policy_document.trust[each.key].json
  tags = merge(var.tags, {
    Service = each.value.name
    Domain  = each.value.domain
  })
}

data "aws_iam_policy_document" "service" {
  for_each = { for s in var.services : s.name => s }

  dynamic "statement" {
    for_each = local.per_service_statements[each.key]
    content {
      sid       = statement.value.sid
      effect    = statement.value.effect
      actions   = statement.value.actions
      resources = statement.value.resources
    }
  }
}

resource "aws_iam_role_policy" "service" {
  for_each = { for s in var.services : s.name => s }
  name     = "irsa-${each.value.name}-policy"
  role     = aws_iam_role.service[each.key].id
  policy   = data.aws_iam_policy_document.service[each.key].json
}
