resource "azurerm_resource_group" "acr" {
  name     = var.acr_resource_group_name
  location = var.location
  tags     = local.tags
}

resource "azurerm_container_registry" "app" {
  name                = var.acr_name
  resource_group_name = azurerm_resource_group.acr.name
  location            = azurerm_resource_group.acr.location
  sku                 = "Basic"
  admin_enabled       = false
  tags                = local.tags
}

resource "azurerm_role_assignment" "github_acr_rbac" {
  scope                = azurerm_resource_group.acr.id
  role_definition_name = "User Access Administrator"
  principal_id         = azurerm_user_assigned_identity.github.principal_id

  skip_service_principal_aad_check = true
}
