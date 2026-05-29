output "vpc_id"   { value = aws_vpc.this.id }
output "vpc_cidr" { value = aws_vpc.this.cidr_block }
output "azs"      { value = local.azs }

output "public_subnet_ids"       { value = [for k in keys(local.public_subnets)       : aws_subnet.this[k].id] }
output "private_app_subnet_ids"  { value = [for k in keys(local.private_app_subnets)  : aws_subnet.this[k].id] }
output "private_spot_subnet_ids" { value = [for k in keys(local.private_spot_subnets) : aws_subnet.this[k].id] }
output "isolated_db_subnet_ids"  { value = [for k in keys(local.isolated_db_subnets)  : aws_subnet.this[k].id] }
output "endpoint_subnet_ids"     { value = [for k in keys(local.endpoint_subnets)     : aws_subnet.this[k].id] }

output "endpoints_sg_id" { value = aws_security_group.endpoints.id }
