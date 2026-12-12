# Copy to terraform.tfvars and fill in. terraform.tfvars is gitignored: the
# subscription id is not a secret, but it identifies your account and there is
# no reason to publish it.

# az account show --query id -o tsv
subscription_id = "00000000-0000-0000-0000-000000000000"

# Used to build the OIDC trust subject, so these must match the repository
# exactly, including capitalisation.
github_owner = "your-github-username"
github_repo  = "photovault"

alert_email = "you@example.com"

# Optional overrides:
# location      = "westeurope"
# budget_amount = 5
#
# Set this to false if you cannot grant admin consent for Microsoft Graph
# permissions in your tenant. CI then cannot manage the Entra app registration,
# so you apply this stack from your laptop instead.
# grant_entra_management_to_ci = true
