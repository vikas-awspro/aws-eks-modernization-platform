################################################################################
# Three-tier VPC (ITDS §2.1). 3 AZs, 4 subnet tiers:
#   public — ALB, NAT Gateway
#   private-app — EKS worker nodes (on-demand)
#   private-spot — EKS Spot node group (batch / analytics)
#   isolated-db — Aurora, ElastiCache, RDS Proxy (no NAT, no internet)
#   endpoint — VPC Interface Endpoints (ECR, Secrets Manager, SQS, SSM, KMS)
################################################################################

data "aws_availability_zones" "available" { state = "available" }

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = merge(var.tags, { Name = "eks-platform-${var.environment}" })
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(var.tags, { Name = "eks-igw-${var.environment}" })
}

############################
# Subnets
############################

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 3)

  subnet_tiers = {
    public      = { cidr_octet = 0,  count_per_az = 1, public = true,  tags = { Tier = "public",      "kubernetes.io/role/elb" = "1" } }
    private_app = { cidr_octet = 10, count_per_az = 1, public = false, tags = { Tier = "private-app", "kubernetes.io/role/internal-elb" = "1" } }
    private_spot = { cidr_octet = 20, count_per_az = 1, public = false, tags = { Tier = "private-spot" } }
    isolated_db = { cidr_octet = 30, count_per_az = 1, public = false, tags = { Tier = "isolated-db" } }
    endpoint    = { cidr_octet = 40, count_per_az = 1, public = false, tags = { Tier = "endpoint" } }
  }

  subnet_index = flatten([
    for tier_name, tier in local.subnet_tiers : [
      for i, az in local.azs : {
        key      = "${tier_name}-${substr(az, -1, 1)}"
        tier     = tier_name
        az       = az
        cidr     = cidrsubnet(var.vpc_cidr, 8, tier.cidr_octet + i)
        public   = tier.public
        tier_tags = tier.tags
      }
    ]
  ])
  subnets = { for s in local.subnet_index : s.key => s }

  public_subnets   = { for k, s in local.subnets : k => s if s.tier == "public" }
  private_app_subnets = { for k, s in local.subnets : k => s if s.tier == "private_app" }
  private_spot_subnets = { for k, s in local.subnets : k => s if s.tier == "private_spot" }
  isolated_db_subnets = { for k, s in local.subnets : k => s if s.tier == "isolated_db" }
  endpoint_subnets    = { for k, s in local.subnets : k => s if s.tier == "endpoint" }
}

resource "aws_subnet" "this" {
  for_each                = local.subnets
  vpc_id                  = aws_vpc.this.id
  cidr_block              = each.value.cidr
  availability_zone       = each.value.az
  map_public_ip_on_launch = each.value.public
  tags = merge(var.tags, each.value.tier_tags, {
    Name = "${each.value.tier}-${each.value.az}-${var.environment}"
  })
}

############################
# NAT Gateways — one per AZ for HA
############################

resource "aws_eip" "nat" {
  for_each = local.public_subnets
  domain   = "vpc"
  tags     = merge(var.tags, { Name = "nat-eip-${each.key}-${var.environment}" })
}

resource "aws_nat_gateway" "this" {
  for_each      = local.public_subnets
  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = aws_subnet.this[each.key].id
  tags          = merge(var.tags, { Name = "nat-${each.key}-${var.environment}" })
  depends_on    = [aws_internet_gateway.this]
}

############################
# Route tables
############################

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = merge(var.tags, { Name = "rt-public-${var.environment}" })
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  for_each       = local.public_subnets
  subnet_id      = aws_subnet.this[each.key].id
  route_table_id = aws_route_table.public.id
}

# Private app + private spot get NAT egress for ECR pulls + AWS API calls
# that don't have a VPC endpoint.
resource "aws_route_table" "private" {
  for_each = merge(local.private_app_subnets, local.private_spot_subnets, local.endpoint_subnets)
  vpc_id   = aws_vpc.this.id
  tags     = merge(var.tags, { Name = "rt-${each.key}-${var.environment}" })
}

resource "aws_route" "private_nat" {
  for_each               = merge(local.private_app_subnets, local.private_spot_subnets)
  route_table_id         = aws_route_table.private[each.key].id
  destination_cidr_block = "0.0.0.0/0"
  # NAT GW is in the matching-AZ public subnet
  nat_gateway_id = aws_nat_gateway.this["public-${substr(each.value.az, -1, 1)}"].id
}

resource "aws_route_table_association" "private" {
  for_each       = merge(local.private_app_subnets, local.private_spot_subnets, local.endpoint_subnets)
  subnet_id      = aws_subnet.this[each.key].id
  route_table_id = aws_route_table.private[each.key].id
}

# Isolated DB tier — no internet route at all.
resource "aws_route_table" "isolated" {
  for_each = local.isolated_db_subnets
  vpc_id   = aws_vpc.this.id
  tags     = merge(var.tags, { Name = "rt-isolated-${each.key}-${var.environment}" })
}

resource "aws_route_table_association" "isolated" {
  for_each       = local.isolated_db_subnets
  subnet_id      = aws_subnet.this[each.key].id
  route_table_id = aws_route_table.isolated[each.key].id
}

############################
# VPC endpoints (no NAT for AWS service calls — ITDS §2.1)
############################

# Gateway endpoints — free, attached to route tables.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = concat(
    [for rt in aws_route_table.private  : rt.id],
    [for rt in aws_route_table.isolated : rt.id],
  )
  tags = merge(var.tags, { Name = "vpce-s3-${var.environment}" })
}

resource "aws_vpc_endpoint" "dynamodb" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.dynamodb"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = concat(
    [for rt in aws_route_table.private  : rt.id],
    [for rt in aws_route_table.isolated : rt.id],
  )
  tags = merge(var.tags, { Name = "vpce-dynamodb-${var.environment}" })
}

# Interface endpoints — placed in the dedicated endpoint subnets.
resource "aws_security_group" "endpoints" {
  name        = "sg-vpc-endpoints-${var.environment}"
  description = "Accepts HTTPS from EKS + Lambda + Aurora SGs"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "HTTPS from VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [aws_vpc.this.cidr_block]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = merge(var.tags, { Name = "sg-vpc-endpoints-${var.environment}" })
}

resource "aws_vpc_endpoint" "interface" {
  for_each = toset([
    "ecr.api", "ecr.dkr",
    "secretsmanager", "sqs", "sns", "events", "kms",
    "ssm", "ssmmessages", "ec2messages",
    "logs", "monitoring", "xray",
    "sts", "elasticfilesystem",
  ])

  vpc_id              = aws_vpc.this.id
  service_name        = "com.amazonaws.${var.region}.${each.value}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [for s in local.endpoint_subnets : aws_subnet.this[s.key].id]
  security_group_ids  = [aws_security_group.endpoints.id]
  private_dns_enabled = true
  tags = merge(var.tags, { Name = "vpce-${replace(each.value, ".", "-")}-${var.environment}" })
}
