# Production environment — high availability configuration

data "azurerm_client_config" "current" {}

locals {
  resource_name_prefix = "${var.environment}-${random_string.suffix.result}"
  common_tags          = merge(var.tags, { Environment = var.environment })
  key_vault_name       = "kv-${substr(var.environment, 0, 4)}-${random_string.suffix.result}"
  infra_nodes_rg_name  = "${var.kubernetes_cluster_name}-${var.environment}-nodes"
}

resource "random_string" "suffix" {
  length  = 8
  special = false
  upper   = false
  numeric = true

  lifecycle {
    ignore_changes = [length, special, upper, numeric]
  }
}

resource "azurerm_resource_group" "main" {
  name     = "${var.resource_group_name}-${var.environment}"
  location = var.location
  tags     = local.common_tags
}

resource "azurerm_kubernetes_cluster" "main" {
  name                = "${var.kubernetes_cluster_name}-${var.environment}"
  location            = var.location
  resource_group_name = azurerm_resource_group.main.name
  dns_prefix          = "${var.kubernetes_cluster_name}-${var.environment}"
  node_resource_group = local.infra_nodes_rg_name
  kubernetes_version  = var.kubernetes_version
  # Keep the OIDC issuer enabled; Azure does not allow disabling it after creation.
  oidc_issuer_enabled = true

  timeouts {
    create = "45m"
    update = "45m"
    delete = "45m"
  }

  default_node_pool {
    name                        = "default"
    os_disk_size_gb             = 100
    vm_size                     = var.vm_size
    temporary_name_for_rotation = "tmpdefault"
    auto_scaling_enabled        = true
    min_count                   = var.node_count
    max_count                   = 10
  }

  dynamic "linux_profile" {
    for_each = fileexists("~/.ssh/id_rsa_azure.pub") ? [1] : []
    content {
      admin_username = "azureuser"
      ssh_key {
        key_data = file("~/.ssh/id_rsa_azure.pub")
      }
    }
  }

  identity {
    type = "SystemAssigned"
  }

  azure_active_directory_role_based_access_control {
    tenant_id          = data.azurerm_client_config.current.tenant_id
    azure_rbac_enabled = false
  }

  local_account_disabled = false

  key_vault_secrets_provider {
    secret_rotation_enabled = true
  }

  network_profile {
    network_plugin = "azure"
    network_policy = "azure"
  }

  lifecycle {
    ignore_changes = [
      kubernetes_version,
      default_node_pool[0].orchestrator_version
    ]
  }

  tags = local.common_tags
}

resource "azurerm_role_assignment" "aks_admin" {
  scope                = azurerm_kubernetes_cluster.main.id
  role_definition_name = "Azure Kubernetes Service Cluster Admin Role"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_role_assignment" "aks_identity_operator" {
  scope                = azurerm_resource_group.main.id
  role_definition_name = "Managed Identity Operator"
  principal_id         = azurerm_kubernetes_cluster.main.identity[0].principal_id
}

resource "azurerm_role_assignment" "aks_network_contributor" {
  scope                = azurerm_resource_group.main.id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_kubernetes_cluster.main.identity[0].principal_id
}

resource "time_sleep" "wait_for_cluster" {
  depends_on = [
    azurerm_kubernetes_cluster.main,
    azurerm_role_assignment.aks_admin,
    azurerm_role_assignment.aks_acr_pull,
    azurerm_role_assignment.aks_identity_operator,
    azurerm_role_assignment.aks_network_contributor
  ]
  create_duration = "90s" # Prod gets longer wait for full RBAC propagation
}

# ===============================
# KEY VAULT
# ===============================

resource "random_password" "postgres_password" {
  count   = var.enable_key_vault ? 1 : 0
  length  = 20
  special = true
  upper   = true
  lower   = true
  numeric = true
}

resource "azurerm_key_vault" "main" {
  count                      = var.enable_key_vault ? 1 : 0
  name                       = local.key_vault_name
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = var.key_vault_sku
  soft_delete_retention_days = 90   # Maximum retention for prod
  purge_protection_enabled   = true # Enabled for prod

  access_policy {
    tenant_id = data.azurerm_client_config.current.tenant_id
    object_id = data.azurerm_client_config.current.object_id

    secret_permissions      = ["Get", "List", "Set", "Delete", "Purge", "Recover"]
    certificate_permissions = ["Get", "List", "Create", "Delete", "Update", "Import"]
    key_permissions         = ["Get", "List", "Create", "Delete", "Update", "Import", "Backup", "Restore"]
  }

  access_policy {
    tenant_id               = data.azurerm_client_config.current.tenant_id
    object_id               = azurerm_kubernetes_cluster.main.identity[0].principal_id
    secret_permissions      = ["Get", "List"]
    certificate_permissions = ["Get", "List"]
  }

  access_policy {
    tenant_id               = data.azurerm_client_config.current.tenant_id
    object_id               = azurerm_kubernetes_cluster.main.key_vault_secrets_provider[0].secret_identity[0].object_id
    secret_permissions      = ["Get", "List"]
    certificate_permissions = ["Get", "List"]
  }

  access_policy {
    tenant_id               = data.azurerm_client_config.current.tenant_id
    object_id               = azurerm_kubernetes_cluster.main.kubelet_identity[0].object_id
    secret_permissions      = ["Get", "List"]
    certificate_permissions = ["Get", "List"]
  }

  tags = local.common_tags
}

resource "azurerm_key_vault_secret" "postgres_username" {
  count        = var.enable_key_vault ? 1 : 0
  name         = "postgres-username"
  value        = var.postgres_username
  key_vault_id = azurerm_key_vault.main[0].id
  content_type = "text/plain"

  lifecycle {
    prevent_destroy      = false
    replace_triggered_by = [azurerm_key_vault.main[0].id]
  }

  depends_on = [azurerm_key_vault.main]
}

resource "azurerm_key_vault_secret" "postgres_password" {
  count        = var.enable_key_vault ? 1 : 0
  name         = "postgres-password"
  value        = var.postgres_password != "" ? var.postgres_password : random_password.postgres_password[0].result
  key_vault_id = azurerm_key_vault.main[0].id
  content_type = "text/plain"

  lifecycle {
    prevent_destroy      = false
    replace_triggered_by = [azurerm_key_vault.main[0].id]
  }

  depends_on = [azurerm_key_vault.main]
}

resource "azurerm_key_vault_secret" "postgres_database" {
  count        = var.enable_key_vault ? 1 : 0
  name         = "postgres-database"
  value        = var.postgres_database
  key_vault_id = azurerm_key_vault.main[0].id
  content_type = "text/plain"

  lifecycle {
    prevent_destroy      = false
    replace_triggered_by = [azurerm_key_vault.main[0].id]
  }

  depends_on = [azurerm_key_vault.main]
}

resource "azurerm_key_vault_secret" "postgres_connection_string" {
  count        = var.enable_key_vault ? 1 : 0
  name         = "postgres-connection-string"
  value        = "postgresql://${var.postgres_username}:${var.postgres_password != "" ? var.postgres_password : random_password.postgres_password[0].result}@postgres:5432/${var.postgres_database}"
  key_vault_id = azurerm_key_vault.main[0].id
  content_type = "text/plain"

  lifecycle {
    prevent_destroy      = false
    replace_triggered_by = [azurerm_key_vault.main[0].id]
  }

  depends_on = [azurerm_key_vault.main]
}
