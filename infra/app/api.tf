resource "aws_apigatewayv2_api" "documents" {
  name          = "${local.project}-documents"
  protocol_type = "HTTP"
  cors_configuration {
    allow_origins = [local.origin]
    allow_methods = ["GET", "POST"]
    allow_headers = ["authorization", "content-type"]
  }
}

resource "aws_apigatewayv2_authorizer" "entra" {
  api_id           = aws_apigatewayv2_api.documents.id
  name             = "Entra"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    audience = [var.cloud.api_client_id]
    issuer   = "https://login.microsoftonline.com/${var.cloud.tenant_id}/v2.0"
  }
}

resource "aws_apigatewayv2_integration" "api" {
  api_id                 = aws_apigatewayv2_api.documents.id
  integration_type       = "HTTP_PROXY"
  integration_method     = "ANY"
  integration_uri        = local.function_url
  payload_format_version = "1.0"
}

resource "aws_apigatewayv2_route" "documents" {
  for_each             = toset(["GET", "POST"])
  api_id               = aws_apigatewayv2_api.documents.id
  route_key            = "${each.value} /documents"
  target               = "integrations/${aws_apigatewayv2_integration.api.id}"
  authorization_type   = "JWT"
  authorizer_id        = aws_apigatewayv2_authorizer.entra.id
  authorization_scopes = ["Documents.Access"]
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.documents.id
  name        = "$default"
  auto_deploy = true
}

output "api_url" {
  value = aws_apigatewayv2_api.documents.api_endpoint
}
