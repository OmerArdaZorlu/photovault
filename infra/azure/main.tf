# Key Vault names are globally unique across all of Azure, so a random suffix
# keeps re-creation possible after a destroy.
resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
}

# Pins the budget start date at first apply. Deriving it from timestamp()
# instead would make the budget show a diff on every single plan.
resource "time_static" "created" {}

resource "azurerm_resource_group" "rg" {
  name     = "${var.project}-rg"
  location = var.location

  tags = local.tags
}

locals {
  tags = {
    Project   = var.project
    ManagedBy = "terraform"
    Stack     = "azure"
  }

  # The URL the browser loads the front end from. The AWS stack reads this
  # through remote state and uses it as the single allowed CORS origin.
  frontend_url = "https://${azurerm_static_web_app.web.default_host_name}"
}
