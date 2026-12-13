mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/example-lambda-api" }
  }
}
mock_provider "azapi" {}
override_resource {
  target = azapi_resource.documents
  values = {
    id = "/subscriptions/12345678-1234-1234-1234-123456789012/resourceGroups/example-app/providers/Microsoft.Storage/storageAccounts/exampledocs/tableServices/default/tables/Documents"
  }
}
override_resource {
  target = azapi_resource.functions
  values = { output = { properties = { defaultHostName = "example-functions.azurewebsites.net" } } }
}
mock_provider "azurerm" {}

variables {
  cloud = {
    functions = {
      group_id       = "/subscriptions/12345678-1234-1234-1234-123456789012/resourceGroups/example-functions"
      group_name     = "example-functions"
      location       = "swedencentral"
      identity_id    = "/subscriptions/12345678-1234-1234-1234-123456789012/resourceGroups/example-functions/providers/Microsoft.ManagedIdentity/userAssignedIdentities/example-runtime"
      client_id      = "12345678-1234-1234-1234-123456789012"
      storage_name   = "examplefunc"
      deployment_url = "https://examplefunc.blob.core.windows.net/deployment"
      vault_uri      = "https://wf-example-kv.vault.azure.net/"
    }
    project            = "example"
    aws_region         = "eu-north-1"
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
      aws_apigatewayv2_integration.api.integration_type == "HTTP_PROXY" &&
      aws_apigatewayv2_integration.api.integration_method == "ANY" &&
      aws_apigatewayv2_integration.api.payload_format_version == "1.0" &&
      aws_apigatewayv2_integration.api.integration_uri == "https://example-functions.azurewebsites.net/api/documents"
    )
    error_message = "GET and POST must proxy the original requests to the HTTPS function."
  }
  assert {
    condition = (
      azurerm_service_plan.functions.sku_name == "FC1" &&
      azapi_resource.functions.body.properties.functionAppConfig.runtime.version == "22" &&
      azapi_resource.functions.body.properties.functionAppConfig.deployment.storage.authentication.userAssignedIdentityResourceId == var.cloud.functions.identity_id &&
      azapi_resource.functions.body.properties.keyVaultReferenceIdentity == var.cloud.functions.identity_id &&
      local.settings.AzureWebJobsStorage__credential == "managedidentity" &&
      local.settings.AzureWebJobsStorage__clientId == var.cloud.functions.client_id &&
      local.settings.QUEUE_SIGNING_KEY == "@Microsoft.KeyVault(SecretUri=https://wf-example-kv.vault.azure.net/secrets/queue-signing-key)" &&
      local.settings.ENTRA_API_CLIENT_ID == var.cloud.api_client_id &&
      local.settings.ENTRA_TENANT_ID == var.cloud.tenant_id &&
      local.settings.TABLE_ENDPOINT == "https://exampledocs.table.core.windows.net"
    )
    error_message = "Functions require Node 22 Flex, managed storage, the original table and Key Vault."
  }
  assert {
    condition = (
      azapi_resource.documents.type == "Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01" &&
      azapi_resource.documents.parent_id == "${var.cloud.storage_account_id}/tableServices/default" &&
      azapi_resource.documents.name == "Documents" &&
      output.table_name == "Documents"
    )
    error_message = "Use the existing Documents table via its ARM table service."
  }
}
