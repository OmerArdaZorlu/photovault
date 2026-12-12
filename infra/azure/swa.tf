# ---------------------------------------------------------------------------
# Web interface (mandatory component, hosted on Azure)
#
# Static Web Apps Free: no monthly charge at all, 100 GB bandwidth per month,
# free managed TLS certificate, and it scales to zero by definition because it
# is a CDN-backed static host with no server behind it.
#
# No repository_url / repository_branch here on purpose: wiring the GitHub
# integration would make Azure generate its own workflow file and push it to
# the repo. The deployment is driven from our own workflow instead, using the
# deployment token that is kept in Key Vault.
# ---------------------------------------------------------------------------

resource "azurerm_static_web_app" "web" {
  name                = "${var.project}-web"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location

  sku_tier = "Free"
  sku_size = "Free"

  # Preview environments would spin up an extra site per pull request. Free tier
  # does not support them, and they are not needed for this project.
  preview_environments_enabled = false

  tags = local.tags
}
