variable "project" {
  description = "Short project slug used as a prefix for every resource name."
  type        = string
  default     = "photovault"
}

variable "aws_region" {
  description = "AWS region. eu-central-1 (Frankfurt) is the closest low-cost region to Turkey."
  type        = string
  default     = "eu-central-1"
}

variable "github_owner" {
  description = "GitHub user or organisation that owns the repository."
  type        = string
}

variable "github_repo" {
  description = "GitHub repository name."
  type        = string
}

variable "github_oidc_provider_arn" {
  description = <<-DESC
    ARN of an existing GitHub OIDC provider in this account. Leave empty to let
    this stack create it. An AWS account can only hold one provider per issuer
    URL, so if you already added GitHub Actions to this account for something
    else, pass the existing ARN here instead of creating a duplicate.
  DESC
  type        = string
  default     = ""
}

variable "alert_email" {
  description = "Address that receives the budget alert."
  type        = string
}

variable "budget_amount" {
  description = "Monthly budget in USD. Alerts fire at 50, 80 and 100 percent of this."
  type        = number
  default     = 5
}

variable "local_dev_origin" {
  description = "Origin the Vite dev server runs on, allowed through CORS so the app works locally."
  type        = string
  default     = "http://localhost:5173"
}

variable "media_retention_days" {
  description = <<-DESC
    How long uploaded originals and generated thumbnails are kept.

    This is a cost control, not a product decision: S3 is only free up to a few
    gigabytes, and a demo app has no reason to keep anything. The DynamoDB rows
    are given a matching TTL so the table does not fill up with records that
    point at objects S3 has already deleted.
  DESC
  type        = number
  default     = 30
}

variable "log_retention_days" {
  description = "CloudWatch log retention. Logs are the one thing here that silently accumulates cost, so it is kept short."
  type        = number
  default     = 7
}
