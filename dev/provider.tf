terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "4.27.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.5.1"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.12.1"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.25.2"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.9"
    }
  }
  required_version = ">= 1.5.0"
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
    virtual_machine_scale_set {
      roll_instances_when_required = true
    }
  }
  # Auth controlled by environment variables:
  # Locally:  az login
  # CI/CD:    ARM_USE_OIDC=true + ARM_USE_CLI=false set in the workflow
  subscription_id = var.subscription_id
}

# Kubernetes and Helm providers use the cluster credentials once the cluster exists.
# During the first apply (Stage 1), these providers are not invoked — only
# azurerm resources are targeted. Stage 2 runs after the cluster is ready.
locals {
  kube_host = try(azurerm_kubernetes_cluster.main.kube_admin_config[0].host, "")
  kube_cert = try(base64decode(azurerm_kubernetes_cluster.main.kube_admin_config[0].client_certificate), "")
  kube_key  = try(base64decode(azurerm_kubernetes_cluster.main.kube_admin_config[0].client_key), "")
  kube_ca   = try(base64decode(azurerm_kubernetes_cluster.main.kube_admin_config[0].cluster_ca_certificate), "")
}

provider "kubernetes" {
  host                   = local.kube_host
  client_certificate     = local.kube_cert
  client_key             = local.kube_key
  cluster_ca_certificate = local.kube_ca
}

provider "helm" {
  kubernetes {
    host                   = local.kube_host
    client_certificate     = local.kube_cert
    client_key             = local.kube_key
    cluster_ca_certificate = local.kube_ca
  }
}
