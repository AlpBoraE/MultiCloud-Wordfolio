mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/example-lambda-api" }
  }
  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:eu-central-1:123456789012:function:example-processor" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::example-uploads-123456789012" }
  }
  mock_resource "aws_apigatewayv2_api" {
    defaults = { execution_arn = "arn:aws:execute-api:eu-central-1:123456789012:example" }
  }
}
mock_provider "azurerm" {}

variables {
  cloud = {
    project            = "example"
    aws_region         = "eu-central-1"
    storage_account_id = "/subscriptions/12345678-1234-1234-1234-123456789012/resourceGroups/example-app/providers/Microsoft.Storage/storageAccounts/exampledocs"
    website_url        = "https://exampledocs.z6.web.core.windows.net/"
    table_endpoint     = "https://exampledocs.table.core.windows.net/"
    tenant_id          = "12345678-1234-1234-1234-123456789012"
    api_client_id      = "87654321-1234-1234-1234-123456789012"
  }
}

run "document_flow" {
  command = apply
  assert {
    condition = length(aws_apigatewayv2_route.documents) == 2 && alltrue([
      for route in aws_apigatewayv2_route.documents :
      route.authorization_type == "JWT" && contains(route.authorization_scopes, "Documents.Access")
    ])
    error_message = "Both document endpoints must require delegated access tokens."
  }
  assert {
    condition = (
      contains(aws_apigatewayv2_authorizer.entra.jwt_configuration[0].audience, var.cloud.api_client_id) &&
      aws_apigatewayv2_authorizer.entra.jwt_configuration[0].issuer == "https://login.microsoftonline.com/${var.cloud.tenant_id}/v2.0" &&
      one(aws_apigatewayv2_api.documents.cors_configuration[0].allow_origins) == "https://exampledocs.z6.web.core.windows.net"
    )
    error_message = "The API must accept the correct tenant, application and website."
  }
  assert {
    condition = (
      aws_s3_bucket_public_access_block.uploads.block_public_acls &&
      aws_s3_bucket_public_access_block.uploads.block_public_policy &&
      aws_s3_bucket_public_access_block.uploads.ignore_public_acls &&
      aws_s3_bucket_public_access_block.uploads.restrict_public_buckets &&
      contains(one(aws_s3_bucket_notification.uploads.lambda_function).events, "s3:ObjectCreated:*") &&
      aws_lambda_permission.uploads.function_name == aws_lambda_function.function["processor"].function_name
    )
    error_message = "Uploads must stay private and trigger the processor."
  }
  assert {
    condition = alltrue([
      for fn in aws_lambda_function.function :
      fn.environment[0].variables.TABLE_URL == "https://exampledocs.table.core.windows.net/Documents" &&
      fn.environment[0].variables.TABLE_SECRET_ARN == aws_secretsmanager_secret.table.arn &&
      length(fn.environment[0].variables) == 3
    ])
    error_message = "Each function needs the Azure table endpoint and a vault reference."
  }
}
