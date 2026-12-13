# ---------------------------------------------------------------------------
# Secrets (mandatory component): Azure Key Vault
#
# What actually goes in here is the Static Web Apps deployment token. That is a
# real secret with a real consumer: the deploy workflow needs it to publish the
# front end, and it must not sit in the repository or in a GitHub secret that
# someone has to paste by hand. CI signs in with OIDC, reads the token from the
# vault at deploy time, and never stores it.
#
# The vault uses RBAC rather than access policies, so permissions are ordinary
# Azure role assignments and are visible in one place.
# ---------------------------------------------------------------------------

resource "azurerm_key_vault" "kv" {
  name                = "${var.project}-kv-${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location

  # This is the tenant that authenticates calls to the vault, which is always
  # the subscription's tenant.
  tenant_id = data.azurerm_client_config.current.tenant_id

  sku_name                   = "standard"
  rbac_authorization_enabled = true

  # Purge protection cannot be switched off once enabled, and it would block
  # terraform destroy for 7 days. For a project that gets destroyed after the
  # recording, that would be actively harmful.
  purge_protection_enabled   = false
  soft_delete_retention_days = 7

  tags = local.tags
}

# The operator running terraform needs data-plane access to write the secret.
# Contributor on the subscription is not enough: Key Vault separates management
# plane from data plane, and secret values are data plane.
resource "azurerm_role_assignment" "operator_secrets" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id

  # The principal is whoever runs terraform, which differs between a laptop
  # apply and a CI apply. Without this, every apply by a different identity
  # tries to delete and recreate this assignment - and the CI identity is only
  # Contributor, which cannot manage role assignments, so the apply 403s. CI
  # already has its own Key Vault access (ci_secrets), so leaving this pinned to
  # whoever first created it is harmless.
  lifecycle {
    ignore_changes = [principal_id]
  }
}

# Role assignments take a few seconds to become effective. Without this wait
# the very first apply reliably fails with a 403 on the secret below.
resource "time_sleep" "wait_for_operator_rbac" {
  depends_on      = [azurerm_role_assignment.operator_secrets]
  create_duration = "30s"
}

resource "azurerm_key_vault_secret" "swa_deployment_token" {
  name         = "swa-deployment-token"
  key_vault_id = azurerm_key_vault.kv.id
  value        = azurerm_static_web_app.web.api_key
  content_type = "text/plain"

  depends_on = [time_sleep.wait_for_operator_rbac]

  tags = local.tags
}
