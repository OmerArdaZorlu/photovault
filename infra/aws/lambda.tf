# ---------------------------------------------------------------------------
# Compute. Two functions, deliberately different in how they are triggered.
#
#   api         - HTTP, behind API Gateway, one function handling every route.
#                 It has no third-party dependencies, so Terraform can zip the
#                 source directory directly.
#   thumbnailer - event-driven, triggered by an S3 object creation. It needs
#                 Pillow, which has to be installed as a Linux wheel, so
#                 scripts/build-lambda.sh populates dist/thumbnailer first.
#
# Both run on arm64. Graviton is about 20 percent cheaper per GB-second than
# x86_64 and the free tier is measured in GB-seconds, so arm64 stretches it
# further for identical code.
# ---------------------------------------------------------------------------

locals {
  lambda_runtime      = "python3.12"
  lambda_architecture = "arm64"

  api_source_dir         = "${path.module}/../../backend/api"
  thumbnailer_build_dir  = "${path.module}/../../dist/thumbnailer"
  lambda_artifact_output = "${path.module}/.build"
}

data "archive_file" "api" {
  type        = "zip"
  source_dir  = local.api_source_dir
  output_path = "${local.lambda_artifact_output}/api.zip"
}

# This fails with "no such file or directory" until the build script has run.
# That is intentional: a plan should not silently succeed against a stale or
# missing artifact. CI runs the build step before terraform plan.
data "archive_file" "thumbnailer" {
  type        = "zip"
  source_dir  = local.thumbnailer_build_dir
  output_path = "${local.lambda_artifact_output}/thumbnailer.zip"
}

# Only the Lambda service may assume either of these roles.
data "aws_iam_policy_document" "lambda_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# ---------------------------------------------------------------------------
# API function
# ---------------------------------------------------------------------------
resource "aws_iam_role" "api" {
  name               = "${var.project}-api-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

data "aws_iam_policy_document" "api" {
  statement {
    sid    = "Logs"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]
    resources = ["${aws_cloudwatch_log_group.api.arn}:*"]
  }

  statement {
    sid    = "PhotoRecords"
    effect = "Allow"
    actions = [
      "dynamodb:Query",
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:DeleteItem",
    ]
    resources = [aws_dynamodb_table.photos.arn]
  }

  # The function never moves object bytes itself, it only signs URLs. But
  # signing a URL for an action requires actually holding that permission.
  statement {
    sid    = "MediaObjects"
    effect = "Allow"
    actions = [
      "s3:PutObject",
      "s3:GetObject",
      "s3:DeleteObject",
    ]
    resources = [
      "${aws_s3_bucket.media.arn}/${local.originals_prefix}*",
      "${aws_s3_bucket.media.arn}/${local.thumbs_prefix}*",
    ]
  }

  statement {
    sid       = "ReadShareLinkKey"
    effect    = "Allow"
    actions   = ["ssm:GetParameter"]
    resources = [aws_ssm_parameter.share_link_key.arn]
  }

  # Decrypting the SecureString goes through KMS. The condition limits this to
  # decryption requests arriving by way of Parameter Store, so the role cannot
  # use the account default key for anything else.
  statement {
    sid       = "DecryptSecureString"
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

resource "aws_iam_role_policy" "api" {
  name   = "${var.project}-api-policy"
  role   = aws_iam_role.api.id
  policy = data.aws_iam_policy_document.api.json
}

# Created explicitly rather than letting Lambda create it on first invocation,
# because only then can a retention period be set. A log group with no
# retention keeps everything forever and quietly bills for it.
resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/${var.project}-api"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "api" {
  function_name = "${var.project}-api"
  role          = aws_iam_role.api.arn

  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256

  runtime       = local.lambda_runtime
  architectures = [local.lambda_architecture]
  handler       = "app.handler"

  memory_size = 256
  timeout     = 10

  environment {
    variables = {
      TABLE_NAME           = aws_dynamodb_table.photos.name
      MEDIA_BUCKET         = aws_s3_bucket.media.id
      ORIGINALS_PREFIX     = local.originals_prefix
      THUMBS_PREFIX        = local.thumbs_prefix
      SHARE_KEY_PARAM      = aws_ssm_parameter.share_link_key.name
      MEDIA_RETENTION_DAYS = tostring(var.media_retention_days)
      FRONTEND_URL         = local.frontend_url
    }
  }

  depends_on = [
    aws_iam_role_policy.api,
    aws_cloudwatch_log_group.api,
  ]
}

# ---------------------------------------------------------------------------
# Thumbnailer function: the event-driven one
# ---------------------------------------------------------------------------
resource "aws_iam_role" "thumbnailer" {
  name               = "${var.project}-thumbnailer-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

data "aws_iam_policy_document" "thumbnailer" {
  statement {
    sid    = "Logs"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]
    resources = ["${aws_cloudwatch_log_group.thumbnailer.arn}:*"]
  }

  # Reads the original it was told about, writes the thumbnail beside it. It
  # holds no permission to write under the originals prefix, which is what
  # makes re-triggering itself impossible rather than merely unlikely.
  statement {
    sid       = "ReadOriginal"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.media.arn}/${local.originals_prefix}*"]
  }

  statement {
    sid       = "WriteThumbnail"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.media.arn}/${local.thumbs_prefix}*"]
  }

  statement {
    sid    = "UpdatePhotoRecord"
    effect = "Allow"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:UpdateItem",
    ]
    resources = [aws_dynamodb_table.photos.arn]
  }
}

resource "aws_iam_role_policy" "thumbnailer" {
  name   = "${var.project}-thumbnailer-policy"
  role   = aws_iam_role.thumbnailer.id
  policy = data.aws_iam_policy_document.thumbnailer.json
}

resource "aws_cloudwatch_log_group" "thumbnailer" {
  name              = "/aws/lambda/${var.project}-thumbnailer"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "thumbnailer" {
  function_name = "${var.project}-thumbnailer"
  role          = aws_iam_role.thumbnailer.arn

  filename         = data.archive_file.thumbnailer.output_path
  source_code_hash = data.archive_file.thumbnailer.output_base64sha256

  runtime       = local.lambda_runtime
  architectures = [local.lambda_architecture]
  handler       = "app.handler"

  # Image decoding is memory-bound, and on Lambda more memory also means more
  # CPU. 1024 MB finishes a typical phone photo several times faster than
  # 256 MB would, for roughly the same number of GB-seconds.
  memory_size = 1024
  timeout     = 60

  environment {
    variables = {
      TABLE_NAME           = aws_dynamodb_table.photos.name
      MEDIA_BUCKET         = aws_s3_bucket.media.id
      THUMBS_PREFIX        = local.thumbs_prefix
      ORIGINALS_PREFIX     = local.originals_prefix
      THUMB_MAX_PX         = "512"
      MEDIA_RETENTION_DAYS = tostring(var.media_retention_days)
    }
  }

  depends_on = [
    aws_iam_role_policy.thumbnailer,
    aws_cloudwatch_log_group.thumbnailer,
  ]
}
