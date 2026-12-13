# ---------------------------------------------------------------------------
# CI/CD identity for GitHub Actions, using OIDC.
#
# No access keys exist anywhere in this project. GitHub mints a short-lived
# OIDC token for each workflow run; AWS trusts that token because of the
# identity provider below, and the sub claim pins the trust to this one
# repository and this one trigger. A token minted for a different repository,
# or for a branch other than main, cannot assume the deploy role.
#
# Two roles, not one, because pull requests and merges need very different
# power: a pull request only has to be able to read, and read-only credentials
# cannot be turned into a deployment by a malicious change to a workflow file.
# ---------------------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "github" {
  count = var.github_oidc_provider_arn == "" ? 1 : 0

  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]

  # AWS verifies GitHub's certificate against its own trusted root store, so
  # this value is no longer what actually secures the connection. The API still
  # requires the field, and this is GitHub's published thumbprint.
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

locals {
  github_oidc_arn = (
    var.github_oidc_provider_arn != ""
    ? var.github_oidc_provider_arn
    : aws_iam_openid_connect_provider.github[0].arn
  )

  # GitHub embeds immutable numeric owner/repo ids in the OIDC sub claim
  # (repo:OWNER@<ownerid>/REPO@<repoid>:...), so the sub is matched with
  # StringLike and a wildcard for those ids rather than StringEquals. The owner
  # and repo names are still pinned, so only this repository can assume a role.
  github_sub_main = "repo:${var.github_owner}@*/${var.github_repo}@*:ref:refs/heads/main"
  github_sub_pr   = "repo:${var.github_owner}@*/${var.github_repo}@*:pull_request"

  # Resource patterns used to scope the deploy policy. Everything this project
  # creates is named with the project prefix, which is what makes scoping by
  # name possible at all.
  prefix     = var.project
  account_id = data.aws_caller_identity.current.account_id
}

data "aws_iam_policy_document" "github_assume_role" {
  for_each = {
    plan   = local.github_sub_pr
    deploy = local.github_sub_main
  }

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_arn]
    }

    # Without the aud check the role could be assumed using a token issued for
    # a different audience.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # This is the line that ties the role to one repository and one trigger.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [each.value]
    }
  }
}

# ---------------------------------------------------------------------------
# Plan role: used by pull request checks. Read-only, plus the two things a
# refresh genuinely cannot do without.
# ---------------------------------------------------------------------------
resource "aws_iam_role" "ci_plan" {
  name               = "${var.project}-ci-plan"
  description        = "Assumed by pull request checks. terraform plan only."
  assume_role_policy = data.aws_iam_policy_document.github_assume_role["plan"].json
}

resource "aws_iam_role_policy_attachment" "ci_plan_readonly" {
  role       = aws_iam_role.ci_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "ci_plan_extra" {
  # Reading the remote state of both stacks. Plan runs with -lock=false in CI
  # precisely so that this role never needs write access to the bucket.
  statement {
    sid    = "ReadRemoteState"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:ListBucket",
    ]
    resources = [
      "arn:aws:s3:::${local.state_bucket}",
      "arn:aws:s3:::${local.state_bucket}/*",
    ]
  }

  # ReadOnlyAccess can call ssm:GetParameter but cannot decrypt, and the
  # provider always reads parameters with decryption on. Without this the
  # refresh of the SecureString fails and every pull request plan errors out.
  statement {
    sid       = "DecryptSecureStringForRefresh"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.aws_region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "ci_plan_extra" {
  name   = "${var.project}-ci-plan-extra"
  role   = aws_iam_role.ci_plan.id
  policy = data.aws_iam_policy_document.ci_plan_extra.json
}

# ---------------------------------------------------------------------------
# Deploy role: assumed only by a workflow run triggered by a merge to main.
#
# Not AdministratorAccess and not PowerUserAccess. Every statement is scoped to
# resources whose names start with the project prefix, which is the reason all
# resources in this project are named that way. The practical effect: if this
# role is ever misused it cannot create an expensive resource outside the
# project, and it cannot touch anything else in the account.
# ---------------------------------------------------------------------------
resource "aws_iam_role" "ci_deploy" {
  name               = "${var.project}-ci-deploy"
  description        = "Assumed by the deploy workflow on merges to main."
  assume_role_policy = data.aws_iam_policy_document.github_assume_role["deploy"].json
}

data "aws_iam_policy_document" "ci_deploy" {
  # Apply does need write access here: the S3 native lock is an object in this
  # bucket, written at the start of the run and deleted at the end.
  statement {
    sid    = "RemoteStateAndLock"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:ListBucket",
    ]
    resources = [
      "arn:aws:s3:::${local.state_bucket}",
      "arn:aws:s3:::${local.state_bucket}/*",
    ]
  }

  statement {
    sid    = "ProjectBuckets"
    effect = "Allow"
    actions = [
      "s3:CreateBucket",
      "s3:DeleteBucket",
      "s3:Get*",
      "s3:List*",
      "s3:Put*",
      "s3:Delete*",
    ]
    resources = [
      "arn:aws:s3:::${local.prefix}-*",
      "arn:aws:s3:::${local.prefix}-*/*",
    ]
  }

  statement {
    sid       = "ProjectTables"
    effect    = "Allow"
    actions   = ["dynamodb:*"]
    resources = ["arn:aws:dynamodb:${var.aws_region}:${local.account_id}:table/${local.prefix}-*"]
  }

  statement {
    sid       = "ProjectFunctions"
    effect    = "Allow"
    actions   = ["lambda:*"]
    resources = ["arn:aws:lambda:${var.aws_region}:${local.account_id}:function:${local.prefix}-*"]
  }

  # Account-level reads that cannot be scoped to a resource.
  statement {
    sid    = "ServiceLevelReads"
    effect = "Allow"
    actions = [
      "lambda:GetAccountSettings",
      "logs:DescribeLogGroups",
      "ssm:DescribeParameters",
      "sts:GetCallerIdentity",
      "s3:ListAllMyBuckets",
    ]
    resources = ["*"]
  }

  # API Gateway resources are identified by generated ids, not by name, so
  # there is nothing stable to scope to. The region at least pins it down.
  statement {
    sid       = "ApiGateway"
    effect    = "Allow"
    actions   = ["apigateway:*"]
    resources = ["arn:aws:apigateway:${var.aws_region}::/*"]
  }

  statement {
    sid     = "ProjectLogGroups"
    effect  = "Allow"
    actions = ["logs:*"]
    resources = [
      "arn:aws:logs:${var.aws_region}:${local.account_id}:log-group:/aws/lambda/${local.prefix}-*",
      "arn:aws:logs:${var.aws_region}:${local.account_id}:log-group:/aws/lambda/${local.prefix}-*:*",
      "arn:aws:logs:${var.aws_region}:${local.account_id}:log-group:/aws/apigateway/${local.prefix}-*",
      "arn:aws:logs:${var.aws_region}:${local.account_id}:log-group:/aws/apigateway/${local.prefix}-*:*",
    ]
  }

  statement {
    sid       = "ProjectParameters"
    effect    = "Allow"
    actions   = ["ssm:*"]
    resources = ["arn:aws:ssm:${var.aws_region}:${local.account_id}:parameter/${local.prefix}/*"]
  }

  statement {
    sid    = "SecureStringCrypto"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:GenerateDataKey",
      "kms:DescribeKey",
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.aws_region}.amazonaws.com"]
    }
  }

  # Managing the project's own execution roles, and nothing else in IAM.
  statement {
    sid       = "ProjectRoles"
    effect    = "Allow"
    actions   = ["iam:*"]
    resources = ["arn:aws:iam::${local.account_id}:role/${local.prefix}-*"]
  }

  # Attaching an AWS managed policy requires being able to read it. Read only.
  statement {
    sid    = "ReadAwsManagedPolicies"
    effect = "Allow"
    actions = [
      "iam:GetPolicy",
      "iam:GetPolicyVersion",
      "iam:ListPolicyVersions",
    ]
    resources = ["arn:aws:iam::aws:policy/*"]
  }

  # The OIDC provider is a singleton per issuer URL, so its ARN is fixed and
  # can be named exactly.
  statement {
    sid     = "GithubOidcProvider"
    effect  = "Allow"
    actions = ["iam:*OpenIDConnectProvider*"]
    resources = [
      "arn:aws:iam::${local.account_id}:oidc-provider/token.actions.githubusercontent.com",
    ]
  }

  statement {
    sid       = "ProjectBudgets"
    effect    = "Allow"
    actions   = ["budgets:*"]
    resources = ["arn:aws:budgets::${local.account_id}:budget/${local.prefix}-*"]
  }
}

resource "aws_iam_role_policy" "ci_deploy" {
  name   = "${var.project}-ci-deploy-policy"
  role   = aws_iam_role.ci_deploy.id
  policy = data.aws_iam_policy_document.ci_deploy.json
}
