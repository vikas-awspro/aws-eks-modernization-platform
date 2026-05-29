terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.40" }
    tls = { source = "hashicorp/tls", version = ">= 4.0" }
  }

  backend "s3" {
    bucket         = "eks-platform-tfstate-prod"
    key            = "secondary/terraform.tfstate"
    region         = "ap-south-1"
    dynamodb_table = "eks-platform-tfstate-lock"
    encrypt        = true
    kms_key_id     = "alias/eks-platform-tfstate"
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project     = "aws-eks-modernization-platform"
      Environment = var.environment
      Region      = "secondary"
      ManagedBy   = "terraform"
    }
  }
}

# Read primary's outputs via cross-region remote state.
data "terraform_remote_state" "primary" {
  backend = "s3"
  config = {
    bucket = "eks-platform-tfstate-prod"
    key    = "primary/terraform.tfstate"
    region = "ap-south-1"
  }
}
