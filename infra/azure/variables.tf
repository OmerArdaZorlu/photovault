variable "project" {
  description = "Short project slug used as a prefix for every resource name."
  type        = string
  default     = "photovault"
}

variable "location" {
  description = "Azure region. Static Web Apps Free is available in a limited set of regions; westeurope is one of them."
  type        = string
  default     = "westeurope"
}

variable "subscription_id" {
  description = "Azure subscription that will hold the resources (the Azure for Students subscription)."
  type        = string
}

variable "github_owner" {
  description = "GitHub user or organisation that owns the repository."
  type        = string
}

variable "github_repo" {
  description = "GitHub repository name."
  type        = string
}

variable "alert_email" {
  description = "Address that receives the budget alert."
  type        = string
}

variable "budget_amount" {
  description = "Monthly budget in USD. Alerts fire at 50%, 80% and 100% of this."
  type        = number
  default     = 5
}

variable "local_dev_origin" {
  description = "Origin the Vite dev server runs on, registered as an extra redirect URI so sign-in works locally."
  type        = string
  default     = "http://localhost:5173"
}

variable "grant_entra_management_to_ci" {
  description = <<-DESC
    Whether CI is allowed to manage the Entra app registration.

    Setting this to true adds a Microsoft Graph Application.ReadWrite.OwnedBy
    grant for the CI identity, which requires tenant admin consent at apply
    time. If you cannot consent in your tenant, set it to false and apply the
    azure stack from your laptop instead (CI then still deploys AWS and the
    front end).
  DESC
  type        = bool
  default     = true
}
