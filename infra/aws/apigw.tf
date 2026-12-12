# ---------------------------------------------------------------------------
# Backend (mandatory component): API Gateway HTTP API in front of Lambda.
#
# HTTP API rather than REST API: about a third of the price, and it has a
# built-in JWT authorizer.
#
# That authorizer is where the two clouds actually meet. It is configured with
# the Entra issuer URL and the accepted audiences, both read out of the Azure
# stack's state. On every request API Gateway fetches the signing keys from
# Microsoft's JWKS endpoint for that tenant, verifies the signature, the
# issuer, the audience and the expiry, and rejects the request before the
# Lambda is ever invoked. So an AWS-managed service is validating a token
# minted by Azure, server side, on every call - not just a browser talking to
# two providers.
#
# The claims survive into the function, which reads the "oid" claim and uses it
# as the DynamoDB partition key. The backend therefore validates the token and
# derives identity from it rather than trusting anything the client sends.
# ---------------------------------------------------------------------------

resource "aws_apigatewayv2_api" "api" {
  name          = "${var.project}-api"
  description   = "PhotoVault API. Authenticated with Microsoft Entra ID."
  protocol_type = "HTTP"

  # API Gateway answers the preflight itself, so the function never has to
  # think about CORS. Origins are an explicit list, not a wildcard.
  cors_configuration {
    allow_origins  = local.allowed_origins
    allow_methods  = ["GET", "POST", "DELETE", "OPTIONS"]
    allow_headers  = ["authorization", "content-type"]
    expose_headers = ["location"]
    max_age        = 3600

    # Tokens travel in the Authorization header, not in cookies, so credential
    # mode stays off.
    allow_credentials = false
  }
}

resource "aws_apigatewayv2_authorizer" "entra" {
  api_id           = aws_apigatewayv2_api.api.id
  name             = "entra-id"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    issuer   = local.entra_issuer_url
    audience = local.entra_audiences
  }
}

resource "aws_apigatewayv2_integration" "api" {
  api_id = aws_apigatewayv2_api.api.id

  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"

  # Shorter than the function timeout so a hung invocation surfaces as a
  # gateway error instead of the browser waiting the full 30 seconds.
  timeout_milliseconds = 15000
}

locals {
  # Routes that require a valid Entra token.
  protected_routes = [
    "GET /photos",
    "POST /photos",
    "DELETE /photos/{photoId}",
    "POST /photos/{photoId}/share",
  ]

  # Routes that are deliberately open.
  #
  #   /health       - so the pipeline can smoke-test the deployment.
  #   /share/{token} - the whole point of a share link is that the recipient
  #                    has no account. The token itself is the credential: it
  #                    carries an expiry and an HMAC signature made with the
  #                    key in Parameter Store, and the endpoint verifies both
  #                    before redirecting to a short-lived presigned S3 URL.
  public_routes = [
    "GET /health",
    "GET /share/{token}",
  ]
}

resource "aws_apigatewayv2_route" "protected" {
  for_each = toset(local.protected_routes)

  api_id    = aws_apigatewayv2_api.api.id
  route_key = each.value
  target    = "integrations/${aws_apigatewayv2_integration.api.id}"

  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.entra.id

  # Requiring the scope as well as a valid signature means a token minted for
  # some other API in the same tenant cannot be replayed against this one.
  authorization_scopes = ["access_as_user"]
}

resource "aws_apigatewayv2_route" "public" {
  for_each = toset(local.public_routes)

  api_id    = aws_apigatewayv2_api.api.id
  route_key = each.value
  target    = "integrations/${aws_apigatewayv2_integration.api.id}"

  authorization_type = "NONE"
}

resource "aws_cloudwatch_log_group" "apigw" {
  name              = "/aws/apigateway/${var.project}-api"
  retention_in_days = var.log_retention_days
}

resource "aws_apigatewayv2_stage" "default" {
  api_id = aws_apigatewayv2_api.api.id

  # The $default stage means the API is served from the root of its own
  # endpoint, so there is no stage name in the URL the front end has to know.
  name        = "$default"
  auto_deploy = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.apigw.arn

    # One JSON object per request. The authorizer error field is included on
    # purpose: a 401 during the demo is almost always a token problem, and this
    # is where you find out which one.
    format = jsonencode({
      requestId        = "$context.requestId"
      requestTime      = "$context.requestTime"
      httpMethod       = "$context.httpMethod"
      routeKey         = "$context.routeKey"
      path             = "$context.path"
      status           = "$context.status"
      responseLatency  = "$context.responseLatency"
      integrationError = "$context.integrationErrorMessage"
      authorizerError  = "$context.authorizer.error"
    })
  }

  default_route_settings {
    # A hard ceiling on how fast this API can be hammered. The free tier is
    # generous but not infinite, and a runaway script in a browser tab should
    # not be able to generate a bill.
    throttling_rate_limit  = 20
    throttling_burst_limit = 40
  }
}

# API Gateway is a separate service and needs explicit permission to invoke the
# function. The source ARN restricts it to this API only.
resource "aws_lambda_permission" "allow_apigw_invoke" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.api.execution_arn}/*/*"
}
