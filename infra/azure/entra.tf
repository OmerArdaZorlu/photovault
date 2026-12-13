# ---------------------------------------------------------------------------
# Authentication (mandatory component): Microsoft Entra ID
#
# One app registration plays two roles at once:
#   - the public client, a single-page application using the authorization code
#     flow with PKCE, so there is no client secret anywhere;
#   - the protected resource, exposing the scope access_as_user. The front end
#     asks for a token for that scope, and the API Gateway JWT authorizer in
#     AWS validates it against this tenant's published keys.
# ---------------------------------------------------------------------------

# The scope needs a stable GUID. Generating it once and keeping it in state
# avoids Entra treating a changed id as "scope deleted, scope created", which
# would invalidate tokens already issued.
resource "random_uuid" "access_as_user_scope" {}

resource "azuread_application" "app" {
  display_name = var.project

  # Only identities from this tenant can sign in. For a course project that is
  # the right default: it keeps the app out of reach of the whole world.
  sign_in_audience = "AzureADMyOrg"

  prevent_duplicate_names = true

  # The current operator stays an owner. When CI is allowed to manage the
  # registration it has to be an owner too, because the Graph permission it is
  # granted below is Application.ReadWrite.OwnedBy.
  owners = compact([
    data.azuread_client_config.current.object_id,
    var.grant_entra_management_to_ci ? azuread_service_principal.ci.object_id : "",
  ])

  api {
    # Version 2 access tokens. This matters for AWS: it makes the issuer the
    # v2.0 endpoint (https://login.microsoftonline.com/<tenant>/v2.0) and puts
    # the application's client id in the aud claim, which is exactly what the
    # API Gateway JWT authorizer is configured to expect.
    requested_access_token_version = 2

    oauth2_permission_scope {
      id                         = random_uuid.access_as_user_scope.result
      value                      = "access_as_user"
      type                       = "User"
      enabled                    = true
      admin_consent_display_name = "Access ${var.project} as the signed-in user"
      admin_consent_description  = "Allows the web app to call the ${var.project} API on behalf of the signed-in user."
      user_consent_display_name  = "Access ${var.project} on your behalf"
      user_consent_description   = "Lets the web app read and manage your own photos."
    }
  }

  single_page_application {
    redirect_uris = [
      "${local.frontend_url}/",
      "${var.local_dev_origin}/",
    ]
  }

  # User.Read is what lets the front end show the signed-in person's name.
  required_resource_access {
    resource_app_id = data.azuread_application_published_app_ids.well_known.result["MicrosoftGraph"]

    resource_access {
      id   = data.azuread_service_principal.msgraph.oauth2_permission_scope_ids["User.Read"]
      type = "Scope"
    }
  }

  tags = ["terraform", var.project]

  # owners resolves to whoever runs terraform plus CI. That set differs between
  # a laptop apply and a CI apply, so without this every apply by a different
  # identity rewrites the owners list. Pinned to avoid that churn; CI manages
  # the app through Application.ReadWrite.OwnedBy as an existing owner.
  #
  # identifier_uris is owned by azuread_application_identifier_uri below. The
  # provider requires it to be ignored here, otherwise every apply removes the
  # URI that the other resource added.
  lifecycle {
    ignore_changes = [owners, identifier_uris]
  }
}

# The identifier URI has to reference the application's own client id, which
# only exists once the application has been created. A separate resource breaks
# that self-reference.
resource "azuread_application_identifier_uri" "app" {
  application_id = azuread_application.app.id
  identifier_uri = "api://${azuread_application.app.client_id}"
}

# The service principal is the tenant-local instance of the registration. It is
# what shows up under Enterprise applications and what consent is recorded
# against.
resource "azuread_service_principal" "app" {
  client_id = azuread_application.app.client_id
  owners    = [data.azuread_client_config.current.object_id]

  # Same reason as the application's owners: the running identity varies
  # between laptop and CI, and a different identity should not churn this.
  lifecycle {
    ignore_changes = [owners]
  }
}

# Well-known first-party application ids (Microsoft Graph and friends), so the
# Graph app id is not a magic GUID copied into the code.
data "azuread_application_published_app_ids" "well_known" {}

data "azuread_service_principal" "msgraph" {
  client_id = data.azuread_application_published_app_ids.well_known.result["MicrosoftGraph"]
}
