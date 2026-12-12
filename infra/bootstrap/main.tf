# ---------------------------------------------------------------------------
# Bootstrap stack - run ONCE, from a laptop, with local state.
#
# Why this stack exists and why its state is local:
# Terraform cannot store its state in a bucket that does not exist yet. So the
# remote-state bucket itself is the one resource that has to be created with
# local state. Everything else in this project (both clouds) uses the remote
# backend that this stack creates. This is the only intentional exception and
# it is documented in the README.
# ---------------------------------------------------------------------------

terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
      Stack     = "bootstrap"
    }
  }
}

variable "project" {
  description = "Short project slug, used as a prefix for every resource name."
  type        = string
  default     = "photovault"
}

variable "aws_region" {
  description = "AWS region that holds the Terraform state bucket."
  type        = string
  default     = "eu-central-1"
}

data "aws_caller_identity" "current" {}

# S3 bucket names are globally unique, so the account id keeps it collision-free.
locals {
  state_bucket_name = "${var.project}-tfstate-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket" "tfstate" {
  bucket = local.state_bucket_name

  # State is the one thing you really do not want to lose to a stray destroy.
  lifecycle {
    prevent_destroy = true
  }
}

# Versioning means a corrupted or truncated state push can be rolled back.
resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  versioning_configuration {
    status = "Enabled"
  }
}

# State files contain resource identifiers and generated secret values, so the
# bucket is encrypted and fully private.
resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Old state versions are not worth paying for forever; 90 days is plenty of
# rollback room and keeps the bucket inside the S3 free allowance.
resource "aws_s3_bucket_lifecycle_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    id     = "expire-noncurrent-state-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 90
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

output "state_bucket" {
  description = "Put this value in the backend block of the aws and azure stacks."
  value       = aws_s3_bucket.tfstate.id
}

output "backend_snippet" {
  description = "Ready-made backend configuration."
  value       = <<-SNIPPET
    terraform {
      backend "s3" {
        bucket       = "${aws_s3_bucket.tfstate.id}"
        key          = "<stack-name>/terraform.tfstate"
        region       = "${var.aws_region}"
        encrypt      = true
        use_lockfile = true
      }
    }
  SNIPPET
}
