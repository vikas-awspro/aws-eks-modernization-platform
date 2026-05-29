region            = "ap-south-1"
secondary_region  = "eu-west-1"
environment       = "prod"
cluster_name      = "eks-platform-prod"

email_subscribers = []
# pagerduty_endpoint sourced from TF_VAR_pagerduty_endpoint
# cognito_user_pool_id sourced from TF_VAR_cognito_user_pool_id
# alb_listener_arn populated after first bootstrap of the NGINX Ingress Controller
