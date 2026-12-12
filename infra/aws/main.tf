locals {
  # Same formula the bootstrap stack uses. Deriving it instead of hard-coding
  # it keeps the account id out of the repository.
  state_bucket = "${var.project}-tfstate-${data.aws_caller_identity.current.account_id}"

  # S3 bucket names are globally unique across all AWS customers.
  media_bucket_name = "${var.project}-media-${data.aws_caller_identity.current.account_id}"

  # Values that come from the other cloud.
  azure            = data.terraform_remote_state.azure.outputs
  frontend_url     = local.azure.frontend_url
  entra_tenant_id  = local.azure.tenant_id
  entra_audiences  = local.azure.entra_token_audiences
  entra_issuer_url = "https://login.microsoftonline.com/${local.azure.tenant_id}/v2.0"

  # Exactly the two origins allowed to call the API: the deployed front end on
  # Azure, and the local dev server.
  allowed_origins = [local.frontend_url, var.local_dev_origin]

  # Objects live under these prefixes. The event notification is filtered on
  # the originals prefix only. Without that filter the thumbnailer would be
  # triggered by its own output and recurse.
  originals_prefix = "originals/"
  thumbs_prefix    = "thumbs/"
}
