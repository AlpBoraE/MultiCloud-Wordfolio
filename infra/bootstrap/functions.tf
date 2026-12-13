# The original website account and Documents table stay in their original region.
variable "functions_location" {
  type    = string
  default = "swedencentral"
}

# Isolate host keys, code and uploads from the website's existing CI grants.
resource "azurerm_resource_group" "functions" {
  name     = "${var.project}-functions"
  location = var.functions_location
}

resource "azurerm_user_assigned_identity" "runtime" {
  name                = "${var.project}-runtime"
  resource_group_name = azurerm_resource_group.functions.name
  location            = azurerm_resource_group.functions.location
}

resource "azurerm_storage_account" "functions" {
  name                            = "${var.project}func"
  resource_group_name             = azurerm_resource_group.functions.name
  location                        = azurerm_resource_group.functions.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = false
}

resource "azurerm_storage_container" "functions" {
  for_each              = toset(["uploads", "deployment"])
  name                  = each.value
  storage_account_id    = azurerm_storage_account.functions.id
  container_access_type = "private"
}

resource "azurerm_storage_queue" "jobs" {
  name               = "word-counts"
  storage_account_id = azurerm_storage_account.functions.id
}

resource "azurerm_key_vault" "runtime" {
  name                       = "wf-${var.project}-kv"
  resource_group_name        = azurerm_resource_group.functions.name
  location                   = azurerm_resource_group.functions.location
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
}

resource "azurerm_role_assignment" "provision_secret" {
  scope                = azurerm_key_vault.runtime.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# Ephemeral input plus a write-only argument keeps the HMAC key out of state,
# saved plans, logs and GitHub. Only a deliberate version bump rotates it.
ephemeral "random_bytes" "signing" {
  length = 32
}

resource "azurerm_key_vault_secret" "signing" {
  name             = "queue-signing-key"
  key_vault_id     = azurerm_key_vault.runtime.id
  value_wo         = ephemeral.random_bytes.signing.hex
  value_wo_version = 1
  depends_on       = [azurerm_role_assignment.provision_secret]
}

resource "azurerm_role_assignment" "runtime" {
  for_each = {
    "Storage Blob Data Owner"        = azurerm_storage_account.functions.id
    "Storage Queue Data Contributor" = azurerm_storage_account.functions.id
    "Storage Table Data Contributor" = "${azurerm_storage_account.app.id}/tableServices/default/tables/Documents"
    "Key Vault Secrets User"         = azurerm_key_vault.runtime.id
  }
  scope                            = each.value
  role_definition_name             = each.key
  principal_id                     = azurerm_user_assigned_identity.runtime.principal_id
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "functions_ci" {
  for_each = {
    "Reader"                    = "plan"
    "Website Contributor"       = "deploy"
    "Web Plan Contributor"      = "deploy"
    "Managed Identity Operator" = "deploy"
  }
  scope                            = each.key == "Managed Identity Operator" ? azurerm_user_assigned_identity.runtime.id : azurerm_resource_group.functions.id
  role_definition_name             = each.key
  principal_id                     = azurerm_user_assigned_identity.github[each.value].principal_id
  skip_service_principal_aad_check = true
}
