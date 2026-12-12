# Copy to terraform.tfvars and fill in.

github_owner = "your-github-username"
github_repo  = "photovault"

alert_email = "you@example.com"

# Optional overrides:
# aws_region           = "eu-central-1"
# budget_amount        = 5
# media_retention_days = 30
# log_retention_days   = 7
#
# Only needed if this AWS account already has a GitHub OIDC provider. An
# account can hold exactly one per issuer URL, so creating a second one fails.
#   aws iam list-open-id-connect-providers
# github_oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
