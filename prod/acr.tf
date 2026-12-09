data "azurerm_container_registry" "app" {
  name                = var.acr_name
  resource_group_name = var.acr_resource_group_name
}

resource "azurerm_role_assignment" "aks_acr_pull" {
  scope                = data.azurerm_container_registry.app.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id

  skip_service_principal_aad_check = true
}

resource "time_sleep" "wait_for_acr_pull" {
  depends_on      = [azurerm_role_assignment.aks_acr_pull]
  create_duration = "60s"
}
