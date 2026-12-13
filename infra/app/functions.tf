locals {
  runtime = var.cloud.functions
  # Only public configuration and a Key Vault reference enter the app state.
  settings = {
    AzureWebJobsStorage__accountName = local.runtime.storage_name
    AzureWebJobsStorage__credential  = "managedidentity"
    AzureWebJobsStorage__clientId    = local.runtime.client_id
    AZURE_CLIENT_ID                  = local.runtime.client_id
    STORAGE_ACCOUNT_NAME             = local.runtime.storage_name
    TABLE_ENDPOINT                   = trimsuffix(var.cloud.table_endpoint, "/")
    ENTRA_TENANT_ID                  = var.cloud.tenant_id
    ENTRA_API_CLIENT_ID              = var.cloud.api_client_id
    QUEUE_SIGNING_KEY                = "@Microsoft.KeyVault(SecretUri=${trimsuffix(local.runtime.vault_uri, "/")}/secrets/queue-signing-key)"
  }
  function_url = "https://${azapi_resource.functions.output.properties.defaultHostName}/api/documents"
}

resource "azurerm_service_plan" "functions" {
  name                = "${local.project}-flex"
  resource_group_name = local.runtime.group_name
  location            = local.runtime.location
  os_type             = "Linux"
  sku_name            = "FC1"
}

# Use the ARM site API so a read-only PR does not need publishing credentials,
# app setting list permissions or storage keys. Flex uses OneDeploy.
resource "azapi_resource" "functions" {
  type      = "Microsoft.Web/sites@2024-04-01"
  name      = "${local.project}-functions"
  parent_id = local.runtime.group_id
  location  = local.runtime.location
  identity {
    type         = "UserAssigned"
    identity_ids = [local.runtime.identity_id]
  }
  body = {
    kind = "functionapp,linux"
    properties = {
      serverFarmId              = azurerm_service_plan.functions.id
      httpsOnly                 = true
      keyVaultReferenceIdentity = local.runtime.identity_id
      siteConfig = {
        minTlsVersion = "1.2"
        ftpsState     = "Disabled"
        appSettings   = [for k, v in local.settings : { name = k, value = v }]
      }
      functionAppConfig = {
        runtime = { name = "node", version = "22" }
        scaleAndConcurrency = {
          maximumInstanceCount = 2
          instanceMemoryMB     = 512
        }
        deployment = {
          storage = {
            type  = "blobContainer"
            value = local.runtime.deployment_url
            authentication = {
              type                           = "UserAssignedIdentity"
              userAssignedIdentityResourceId = local.runtime.identity_id
            }
          }
        }
      }
    }
  }
  response_export_values = ["properties.defaultHostName"]
}

output "function_url" {
  value = local.function_url
}
output "function_app_name" {
  value = azapi_resource.functions.name
}
output "function_resource_group" {
  value = local.runtime.group_name
}
