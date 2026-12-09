variable "subscription_id" {
  description = "Subscription where Terraform state and the GitHub identity will be created"
  type        = string

  validation {
    condition     = can(regex("^[0-9a-fA-F-]{36}$", var.subscription_id))
    error_message = "subscription_id must be an Azure subscription UUID."
  }
}

variable "location" {
  description = "Azure region for the bootstrap resources"
  type        = string
  default     = "northcentralus"
}

variable "acr_resource_group_name" {
  description = "Resource group for the shared application container registry"
  type        = string
  default     = "aks-gitops-acr-rg"
}

variable "acr_name" {
  description = "Globally unique name for the shared application container registry"
  type        = string
  default     = "ariflabsgitops"

  validation {
    condition     = can(regex("^[A-Za-z0-9]{5,50}$", var.acr_name))
    error_message = "ACR names must contain 5-50 letters or numbers."
  }
}

variable "state_resource_group_name" {
  description = "Resource group for the remote Terraform state account"
  type        = string
  default     = "tfstate-rg"
}

variable "storage_account_name" {
  description = "Globally unique Azure Storage account name for Terraform state"
  type        = string
  default     = "tfstateaksgitops"

  validation {
    condition     = can(regex("^[a-z0-9]{3,24}$", var.storage_account_name))
    error_message = "Storage account names must be 3-24 lowercase letters or numbers."
  }
}

variable "state_container_name" {
  description = "Blob container for Terraform state"
  type        = string
  default     = "tfstate"
}

variable "identity_resource_group_name" {
  description = "Resource group for the GitHub Actions managed identity"
  type        = string
  default     = "terraform-identity-rg"
}

variable "identity_name" {
  description = "User-assigned managed identity name for GitHub Actions"
  type        = string
  default     = "terraform-aks-gitops-identity"
}

variable "github_repository" {
  description = "GitHub repository in owner/name format"
  type        = string
  default     = "afkhan2021/azure-aks-terraform-infra"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must be in owner/name format."
  }
}

variable "github_owner_id" {
  description = "Immutable GitHub owner ID used in the OIDC subject claim"
  type        = string
  default     = "90077167"

  validation {
    condition     = can(regex("^[0-9]+$", var.github_owner_id))
    error_message = "github_owner_id must contain only digits."
  }
}

variable "github_repository_id" {
  description = "Immutable GitHub repository ID used in the OIDC subject claim"
  type        = string
  default     = "1482344668"

  validation {
    condition     = can(regex("^[0-9]+$", var.github_repository_id))
    error_message = "github_repository_id must contain only digits."
  }
}
