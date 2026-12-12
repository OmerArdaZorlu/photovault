# These outputs are the contract between this stack and everything downstream:
# the AWS stack reads them through terraform_remote_state, and the front-end
# build reads them to configure MSAL.

output "tenant_id" {
  description = "Entra tenant that issues the tokens. The AWS JWT authorizer derives the issuer URL from it."
  value       = data.azurerm_client_config.current.tenant_id
}

output "entra_client_id" {
  description = "Application (client) id of the Entra app registration."
  value       = azuread_application.app.client_id
}

output "entra_api_scope" {
  description = "Scope the front end requests a token for."
  value       = "api://${azuread_application.app.client_id}/access_as_user"
}

output "entra_token_audiences" {
  description = <<-DESC
    Accepted aud claim values, passed straight into the API Gateway JWT
    authorizer. A v2 access token carries the bare client id, but the App ID URI
    form is accepted as well so that the API keeps working if the token version
    is ever changed back to 1.
  DESC
  value = [
    azuread_application.app.client_id,
    azuread_application_identifier_uri.app.identifier_uri,
  ]
}

output "frontend_url" {
  description = "Public URL of the front end. The AWS stack allows exactly this origin for CORS."
  value       = local.frontend_url
}

output "static_web_app_name" {
  description = "Needed by the deploy workflow."
  value       = azurerm_static_web_app.web.name
}

output "resource_group_name" {
  value = azurerm_resource_group.rg.name
}

output "key_vault_name" {
  description = "Vault the deploy workflow reads the Static Web Apps token from."
  value       = azurerm_key_vault.kv.name
}

output "swa_token_secret_name" {
  value = azurerm_key_vault_secret.swa_deployment_token.name
}

output "ci_client_id" {
  description = "Set this as the AZURE_CLIENT_ID repository variable in GitHub."
  value       = azuread_application.ci.client_id
}

output "ci_tenant_id" {
  description = "Set this as the AZURE_TENANT_ID repository variable in GitHub."
  value       = data.azurerm_client_config.current.tenant_id
}

output "ci_subscription_id" {
  description = "Set this as the AZURE_SUBSCRIPTION_ID repository variable in GitHub."
  value       = var.subscription_id
}
