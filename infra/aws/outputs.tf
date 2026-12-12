output "api_base_url" {
  description = "Root URL of the HTTP API. The front end is built with this value baked in."
  value       = aws_apigatewayv2_api.api.api_endpoint
}

output "media_bucket" {
  description = "Private bucket holding originals and thumbnails."
  value       = aws_s3_bucket.media.id
}

output "photos_table" {
  value = aws_dynamodb_table.photos.name
}

output "share_link_key_parameter" {
  description = "Parameter Store path of the share-link signing key. The value itself is never output."
  value       = aws_ssm_parameter.share_link_key.name
}

output "entra_issuer_url" {
  description = "Issuer the JWT authorizer validates against. Useful when debugging a 401."
  value       = local.entra_issuer_url
}

output "ci_plan_role_arn" {
  description = "Set this as the AWS_PLAN_ROLE_ARN repository variable in GitHub."
  value       = aws_iam_role.ci_plan.arn
}

output "ci_deploy_role_arn" {
  description = "Set this as the AWS_DEPLOY_ROLE_ARN repository variable in GitHub."
  value       = aws_iam_role.ci_deploy.arn
}

# One output the front-end build consumes, so there is a single place where the
# contract between infrastructure and application is written down. The GA4
# measurement id is not here on purpose: it is not produced by Terraform, and
# it is supplied as a GitHub repository variable instead.
output "frontend_env" {
  description = "Values the Vite build needs. Written to frontend/.env.production by the deploy workflow."
  value = {
    VITE_API_BASE_URL    = aws_apigatewayv2_api.api.api_endpoint
    VITE_ENTRA_TENANT_ID = local.azure.tenant_id
    VITE_ENTRA_CLIENT_ID = local.azure.entra_client_id
    VITE_ENTRA_API_SCOPE = local.azure.entra_api_scope
    VITE_REDIRECT_URI    = "${local.frontend_url}/"
  }
}
