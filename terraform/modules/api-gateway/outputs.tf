output "api_id"          { value = aws_apigatewayv2_api.this.id }
output "api_endpoint"    { value = aws_apigatewayv2_api.this.api_endpoint }
output "stage_arn"       { value = aws_apigatewayv2_stage.this.arn }
output "vpc_link_id"     { value = aws_apigatewayv2_vpc_link.this.id }
