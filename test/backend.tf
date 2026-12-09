terraform {
  backend "azurerm" {
    resource_group_name  = "tfstate-rg"
    storage_account_name = "tfstateaksgitops"
    container_name       = "tfstate"
    key                  = "test.gitops.tfstate"
    use_azuread_auth     = true
    # use_oidc = true is set via ARM_USE_OIDC env var in CI/CD
    # locally it falls back to az login (use_azuread_auth = true handles both)
  }
}
