################################################################################
# Karpenter — IAM roles + SQS interruption queue. The Karpenter controller
# itself is installed via Helm in the cluster bootstrap (helm/argocd-bootstrap).
# This module only sets up the AWS-side prerequisites.
################################################################################

############################
# IRSA role for the Karpenter controller
############################

data "aws_iam_policy_document" "controller_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_provider_url}:sub"
      values   = ["system:serviceaccount:karpenter:karpenter"]
    }
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_provider_url}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "controller" {
  name               = "karpenter-controller-${var.cluster_name}"
  assume_role_policy = data.aws_iam_policy_document.controller_trust.json
  tags               = var.tags
}

data "aws_iam_policy_document" "controller" {
  statement {
    sid    = "EC2NodeProvisioning"
    effect = "Allow"
    actions = [
      "ec2:CreateLaunchTemplate", "ec2:CreateFleet", "ec2:RunInstances",
      "ec2:CreateTags", "ec2:TerminateInstances", "ec2:DeleteLaunchTemplate",
      "ec2:DescribeAvailabilityZones", "ec2:DescribeImages", "ec2:DescribeInstances",
      "ec2:DescribeInstanceTypes", "ec2:DescribeInstanceTypeOfferings",
      "ec2:DescribeLaunchTemplates", "ec2:DescribeSecurityGroups", "ec2:DescribeSpotPriceHistory",
      "ec2:DescribeSubnets", "ec2:DescribeNetworkInterfaces",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "PassNodeRole"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = [var.node_role_arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ec2.amazonaws.com"]
    }
  }
  statement {
    sid       = "ClusterDescribe"
    effect    = "Allow"
    actions   = ["eks:DescribeCluster"]
    resources = [var.cluster_arn]
  }
  statement {
    sid       = "InstanceProfile"
    effect    = "Allow"
    actions   = ["iam:CreateInstanceProfile", "iam:DeleteInstanceProfile", "iam:AddRoleToInstanceProfile", "iam:RemoveRoleFromInstanceProfile", "iam:TagInstanceProfile", "iam:GetInstanceProfile"]
    resources = ["*"]
  }
  statement {
    sid       = "InterruptionQueue"
    effect    = "Allow"
    actions   = ["sqs:DeleteMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl", "sqs:ReceiveMessage"]
    resources = [aws_sqs_queue.interruption.arn]
  }
  statement {
    sid       = "Pricing"
    effect    = "Allow"
    actions   = ["pricing:GetProducts"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "controller" {
  name   = "karpenter-controller"
  role   = aws_iam_role.controller.id
  policy = data.aws_iam_policy_document.controller.json
}

############################
# Spot interruption + scheduled-event queue
############################

resource "aws_sqs_queue" "interruption" {
  name                       = "karpenter-${var.cluster_name}"
  message_retention_seconds  = 300
  sqs_managed_sse_enabled    = true
  tags                       = var.tags
}

resource "aws_sqs_queue_policy" "interruption" {
  queue_url = aws_sqs_queue.interruption.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = ["events.amazonaws.com", "sqs.amazonaws.com"] }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.interruption.arn
    }]
  })
}

# EventBridge rules that publish EC2 events into the interruption queue.
locals {
  event_rules = {
    spot_interruption  = "EC2 Spot Instance Interruption Warning"
    scheduled_event    = "AWS Health Event"
    instance_state     = "EC2 Instance State-change Notification"
    rebalance          = "EC2 Instance Rebalance Recommendation"
  }
}

resource "aws_cloudwatch_event_rule" "karpenter" {
  for_each      = local.event_rules
  name          = "karpenter-${var.cluster_name}-${each.key}"
  description   = "Forward ${each.value} into the Karpenter interruption queue"
  event_pattern = jsonencode({ "detail-type" = [each.value] })
  tags          = var.tags
}

resource "aws_cloudwatch_event_target" "karpenter" {
  for_each  = local.event_rules
  rule      = aws_cloudwatch_event_rule.karpenter[each.key].name
  target_id = "karpenter-queue"
  arn       = aws_sqs_queue.interruption.arn
}
