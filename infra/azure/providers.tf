terraform {
  required_version = ">= 1.10.0"

  # Remote state lives in the S3 bucket created by infra/bootstrap.
  # The bucket name is passed at init time (scripts/init.sh writes backend.hcl)
  # so that no account identifier is committed to a public repository:
  #   terraform init -backend-config=backend.hcl
  backend "s3" {
    key          = "azure/terraform.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.13"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.10"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    time = {
      source  = "hashicorp/time"
      version = ">= 0.11, < 1.0"
    }
  }
}

provider "azurerm" {
  subscription_id = var.subscription_id
  features {}
}

# Identity and resources deliberately live in the same tenant.
#
# Splitting them is possible but only half works: the CI service principal has
# to exist in the subscription's own tenant for azurerm_role_assignment to
# accept it, so a separate identity tenant would leave CI unable to deploy.
# If your university tenant blocks app registrations, the working answer is to
# create your own Entra tenant with its own subscription and run the whole
# stack there - every Azure service used here is free, so the student credit is
# not needed. See the README.
provider "azuread" {
  tenant_id = data.azurerm_client_config.current.tenant_id
}

data "azurerm_client_config" "current" {}
data "azuread_client_config" "current" {}
