# Isolate the federated identities from the resources they can manage.
resource "azurerm_resource_group" "ci" {
  name     = "${var.project}-ci"
  location = var.azure_location
}

resource "azurerm_resource_group" "app" {
  name     = "${var.project}-app"
  location = var.azure_location
}

resource "azurerm_user_assigned_identity" "github" {
  for_each            = local.subjects
  name                = "${var.project}-${each.key}"
  location            = azurerm_resource_group.ci.location
  resource_group_name = azurerm_resource_group.ci.name
}

resource "azurerm_federated_identity_credential" "github" {
  for_each                  = local.subjects
  name                      = "github-${each.key}"
  user_assigned_identity_id = azurerm_user_assigned_identity.github[each.key].id
  issuer                    = local.github_issuer
  subject                   = each.value
  audience                  = ["api://AzureADTokenExchange"]
}

resource "azurerm_role_assignment" "github" {
  for_each = {
    "Reader"                         = "plan"
    "Storage Blob Data Reader"       = "plan"
    "Storage Account Contributor"    = "deploy"
    "Storage Blob Data Contributor"  = "deploy"
    "Storage Table Data Contributor" = "deploy"
  }
  scope                            = azurerm_resource_group.app.id
  role_definition_name             = each.key
  principal_id                     = azurerm_user_assigned_identity.github[each.value].principal_id
  skip_service_principal_aad_check = true
}
