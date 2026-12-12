terraform {
  required_version = ">= 1.10.0"

  # Bucket name is supplied at init time from backend.hcl (see scripts/init.sh)
  # so no account identifier is committed to a public repository.
  backend "s3" {
    key          = "aws/terraform.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.8"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
      Stack     = "aws"
    }
  }
}

data "aws_caller_identity" "current" {}

# ---------------------------------------------------------------------------
# This is the seam between the two clouds.
#
# The Azure stack owns the identity (tenant, app registration, accepted
# audiences) and the front-end URL. Rather than copying those values into
# variables by hand, this stack reads them straight out of the Azure stack
# state. That makes the dependency explicit and one-directional:
#
#     azure stack  ->  aws stack  ->  front-end build
#
# so there is no circular reference to untangle, and the Azure stack must be
# applied first.
# ---------------------------------------------------------------------------
data "terraform_remote_state" "azure" {
  backend = "s3"

  config = {
    bucket = local.state_bucket
    key    = "azure/terraform.tfstate"
    region = var.aws_region
  }
}
