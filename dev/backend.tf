terraform {
  backend "azurerm" {
    resource_group_name  = "tfstate-rg"
    storage_account_name = "tfstatebaivabremote"
    container_name       = "tfstate"
    key                  = "dev.gitops.tfstate"
    subscription_id      = "7215a4b7-1045-4e00-810b-4e0ce22d899e"
    use_azuread_auth     = true
    use_oidc             = true
  }
}
