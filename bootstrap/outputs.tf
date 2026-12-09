output "github_client_id" {
  description = "Client ID to set as the AZURE_CLIENT_ID GitHub Actions secret"
  value       = azurerm_user_assigned_identity.github.client_id
}

output "github_principal_id" {
  description = "Principal ID of the GitHub Actions managed identity"
  value       = azurerm_user_assigned_identity.github.principal_id
}

output "tenant_id" {
  description = "Tenant ID to set as the AZURE_TENANT_ID GitHub Actions secret"
  value       = data.azurerm_client_config.current.tenant_id
}

output "subscription_id" {
  description = "Subscription ID to set as the AZURE_SUBSCRIPTION_ID GitHub Actions secret"
  value       = var.subscription_id
}

output "state_resource_group_name" {
  description = "Resource group containing the Terraform state storage account"
  value       = azurerm_resource_group.state.name
}

output "storage_account_name" {
  description = "Storage account name to configure in the environment backends"
  value       = azurerm_storage_account.state.name
}

output "state_container_name" {
  description = "Blob container containing the Terraform state"
  value       = azurerm_storage_container.state.name
}

output "container_registry_name" {
  description = "Name of the shared Azure Container Registry"
  value       = azurerm_container_registry.app.name
}

output "container_registry_login_server" {
  description = "Login server for the shared Azure Container Registry"
  value       = azurerm_container_registry.app.login_server
}
