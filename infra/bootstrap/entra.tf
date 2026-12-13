# The initial operator can register Entra apps. The CI identities never need
# Microsoft Graph write access. Reserve the website hostname before registration.
provider "azuread" {
  tenant_id = data.azurerm_client_config.current.tenant_id
}

resource "azurerm_storage_account" "app" {
  name                            = "${var.project}docs"
  resource_group_name             = azurerm_resource_group.app.name
  location                        = azurerm_resource_group.app.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
}

locals {
  website_url = "${trimsuffix(azurerm_storage_account.app.primary_web_endpoint, "/")}/"
  scope_id    = uuidv5("url", "https://${var.project}docs/permissions/Documents.Access")
}

resource "azuread_application" "api" {
  display_name     = "${var.project}-api"
  sign_in_audience = "AzureADMyOrg"
  api {
    requested_access_token_version = 2
    oauth2_permission_scope {
      id                         = local.scope_id
      value                      = "Documents.Access"
      type                       = "User"
      admin_consent_display_name = "Upload and list personal documents"
      admin_consent_description  = "Allow users to upload documents and view their own word counts."
      user_consent_display_name  = "Access your documents"
      user_consent_description   = "Upload documents and view your own word counts."
    }
  }

  lifecycle {
    ignore_changes = [identifier_uris] # Managed below using this app's generated ID.
  }
}

resource "azuread_application_identifier_uri" "api" {
  application_id = azuread_application.api.id
  identifier_uri = "api://${azuread_application.api.client_id}"
}

resource "azuread_application" "frontend" {
  display_name     = "${var.project}-web"
  sign_in_audience = "AzureADMyOrg"
  single_page_application {
    redirect_uris = [local.website_url, "${local.website_url}redirect.html"]
  }
  required_resource_access {
    resource_app_id = azuread_application.api.client_id
    resource_access {
      id   = local.scope_id
      type = "Scope"
    }
  }
}

resource "azuread_service_principal" "api" {
  client_id = azuread_application.api.client_id
}

resource "azuread_service_principal" "frontend" {
  client_id = azuread_application.frontend.client_id
}

resource "azuread_application_pre_authorized" "frontend" {
  application_id       = azuread_application.api.id
  authorized_client_id = azuread_application.frontend.client_id
  permission_ids       = [local.scope_id]
  depends_on           = [azuread_application_identifier_uri.api]
}

# A single GitHub Actions repository variable. Never include keys or tokens.
output "cloud_config" {
  value = {
    project            = var.project
    aws_region         = var.aws_region
    state_bucket       = aws_s3_bucket.state.id
    aws_plan_role      = aws_iam_role.github["plan"].arn
    aws_deploy_role    = aws_iam_role.github["deploy"].arn
    azure_plan_id      = azurerm_user_assigned_identity.github["plan"].client_id
    azure_deploy_id    = azurerm_user_assigned_identity.github["deploy"].client_id
    tenant_id          = data.azurerm_client_config.current.tenant_id
    subscription_id    = data.azurerm_client_config.current.subscription_id
    storage_account    = azurerm_storage_account.app.name
    storage_account_id = azurerm_storage_account.app.id
    website_url        = local.website_url
    table_endpoint     = azurerm_storage_account.app.primary_table_endpoint
    api_client_id      = azuread_application.api.client_id
    spa_client_id      = azuread_application.frontend.client_id
    functions = {
      group_id       = azurerm_resource_group.functions.id
      group_name     = azurerm_resource_group.functions.name
      location       = azurerm_resource_group.functions.location
      identity_id    = azurerm_user_assigned_identity.runtime.id
      client_id      = azurerm_user_assigned_identity.runtime.client_id
      storage_name   = azurerm_storage_account.functions.name
      deployment_url = "${azurerm_storage_account.functions.primary_blob_endpoint}${azurerm_storage_container.functions["deployment"].name}"
      vault_uri      = azurerm_key_vault.runtime.vault_uri
    }
  }
}
