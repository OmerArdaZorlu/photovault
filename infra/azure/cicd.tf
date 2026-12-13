# ---------------------------------------------------------------------------
# CI/CD identity for GitHub Actions, using OIDC.
#
# No client secret exists anywhere. GitHub mints a short-lived OIDC token for
# the workflow run, Entra trusts that token because of the federated identity
# credentials below, and hands back an Azure access token. Nothing to rotate
# and nothing to leak.
#
# A production setup would use two identities, one read-only for plan and one
# with write access for apply. This project uses a single identity and relies
# on the workflow definition plus GitHub environment protection to keep apply
# on merges to main only - a trade-off made to keep the Graph permissions that
# have to be consented to down to the minimum.
# ---------------------------------------------------------------------------

resource "azuread_application" "ci" {
  display_name            = "${var.project}-github-actions"
  sign_in_audience        = "AzureADMyOrg"
  prevent_duplicate_names = true
  owners                  = [data.azuread_client_config.current.object_id]

  tags = ["terraform", var.project, "ci"]

  # owners resolves to whoever runs terraform: the operator on a laptop, the
  # CI identity itself in a workflow. CI is not an owner of its own
  # registration and Application.ReadWrite.OwnedBy cannot change one it does
  # not own, so letting the list churn makes every CI apply fail with a 403.
  lifecycle {
    ignore_changes = [owners]
  }
}

resource "azuread_service_principal" "ci" {
  client_id = azuread_application.ci.client_id
  owners    = [data.azuread_client_config.current.object_id]

  # Same reason as the registration above.
  lifecycle {
    ignore_changes = [owners]
  }
}

# The subject has to match the claim GitHub puts in the OIDC token exactly.
# One credential per trusted trigger: merges to main, and pull requests.
locals {
  # GitHub embeds immutable numeric owner/repo ids in the OIDC sub claim
  # (repo:OWNER@<ownerid>/REPO@<repoid>:...). Azure federated credentials match
  # the sub exactly and do not support wildcards, so the ids are pinned here.
  # These ids are immutable for this owner/repo (owner 183855973, repo
  # 1494352135), which is the whole point of the format.
  ci_federated_subjects = {
    main = "repo:${var.github_owner}@183855973/${var.github_repo}@1494352135:ref:refs/heads/main"
    pr   = "repo:${var.github_owner}@183855973/${var.github_repo}@1494352135:pull_request"
  }
}

resource "azuread_application_federated_identity_credential" "ci" {
  for_each = local.ci_federated_subjects

  application_id = azuread_application.ci.id
  display_name   = "github-${each.key}"
  description    = "GitHub Actions OIDC for ${var.github_owner}/${var.github_repo} (${each.key})"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = each.value
}

# Contributor is scoped to the subscription rather than the resource group
# because this stack creates the resource group itself, and because the
# consumption budget is a subscription-level resource.
resource "azurerm_role_assignment" "ci_contributor" {
  scope                = "/subscriptions/${var.subscription_id}"
  role_definition_name = "Contributor"
  principal_id         = azuread_service_principal.ci.object_id
  principal_type       = "ServicePrincipal"
}

# Separate assignment because Contributor does not include Key Vault data plane.
resource "azurerm_role_assignment" "ci_secrets" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = azuread_service_principal.ci.object_id
  principal_type       = "ServicePrincipal"
}

# Microsoft Graph permissions, needed only so that CI can manage the Entra app
# registration in this same stack.
#
#   Application.ReadWrite.OwnedBy - create and update applications it owns.
#                                   This is why the CI principal is listed as
#                                   an owner of the app registration.
#   Application.Read.All          - read the Microsoft Graph service principal,
#                                   which the stack looks up to resolve the
#                                   User.Read scope id.
#
# Granting these requires tenant admin consent at apply time. If you cannot
# consent, set grant_entra_management_to_ci = false and apply this stack from
# your laptop; CI will still deploy AWS and the front end.
resource "azuread_app_role_assignment" "ci_graph" {
  for_each = var.grant_entra_management_to_ci ? toset([
    "Application.ReadWrite.OwnedBy",
    "Application.Read.All",
  ]) : toset([])

  app_role_id         = data.azuread_service_principal.msgraph.app_role_ids[each.key]
  principal_object_id = azuread_service_principal.ci.object_id
  resource_object_id  = data.azuread_service_principal.msgraph.object_id
}
