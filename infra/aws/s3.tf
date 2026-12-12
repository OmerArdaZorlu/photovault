# ---------------------------------------------------------------------------
# Object storage (mandatory component): private S3 bucket.
#
# The browser never gets AWS credentials. It asks the API for a presigned PUT
# URL, uploads straight to S3 with it, and that upload is what fires the
# event-driven function. Nothing in this bucket is publicly readable.
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "media" {
  bucket = local.media_bucket_name

  # So that terraform destroy actually finishes after the recording.
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "media" {
  bucket                  = aws_s3_bucket.media.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "media" {
  bucket = aws_s3_bucket.media.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_ownership_controls" "media" {
  bucket = aws_s3_bucket.media.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# The browser uploads directly to S3, so S3 itself has to answer the preflight.
# The CORS configuration on API Gateway does not cover this: S3 is a different
# host and answers its own OPTIONS request.
resource "aws_s3_bucket_cors_configuration" "media" {
  bucket = aws_s3_bucket.media.id

  cors_rule {
    allowed_origins = local.allowed_origins
    allowed_methods = ["PUT", "GET", "HEAD"]
    allowed_headers = ["*"]
    expose_headers  = ["ETag"]
    max_age_seconds = 3600
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "media" {
  bucket = aws_s3_bucket.media.id

  rule {
    id     = "expire-media"
    status = "Enabled"

    filter {}

    expiration {
      days = var.media_retention_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

# ---------------------------------------------------------------------------
# Serverless function trigger (mandatory component).
#
# This is the non-HTTP trigger the brief asks for: the function runs because an
# object appeared in S3, not because someone called an endpoint.
# ---------------------------------------------------------------------------
resource "aws_s3_bucket_notification" "media" {
  bucket = aws_s3_bucket.media.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.thumbnailer.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = local.originals_prefix
  }

  # S3 refuses to create the notification until the permission already exists.
  depends_on = [aws_lambda_permission.allow_s3_invoke]
}

resource "aws_lambda_permission" "allow_s3_invoke" {
  statement_id  = "AllowExecutionFromS3Bucket"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.thumbnailer.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.media.arn

  # Without this, a bucket with the same name in another account could invoke
  # the function.
  source_account = data.aws_caller_identity.current.account_id
}
