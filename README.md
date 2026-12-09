# AKS GitOps with Terraform and ArgoCD

**Author:** Arif Khan ([@afkhan2021](https://github.com/afkhan2021))

A production-ready setup for deploying a 3-tier application to Azure Kubernetes Service (AKS) using GitOps principles — Terraform provisions the infrastructure, ArgoCD manages continuous deployment, and GitHub Actions automates the entire pipeline via OIDC authentication.

---

## Architecture

> 📐 Editable source: [`docs/aks-gitops-architecture.drawio`](docs/aks-gitops-architecture.drawio)

```mermaid
flowchart LR
  subgraph GitHub["GitHub"]
    Dev["Developer"] --> Repo["Repository"]
    Repo -->|"Path-filtered push / PR"| Actions["GitHub Actions<br/>PR: plan<br/>dev/test push: apply<br/>prod push: plan only<br/>Manual: plan/apply/destroy"]
  end

  Bootstrap["Bootstrap Terraform<br/>local state"]

  subgraph Azure["Azure · North Central US"]
    Identity["User-assigned identity<br/>terraform-aks-gitops-identity"]
    State["Azure Blob state<br/>dev/test/prod state keys"]
    EnvRG["Per-environment resource groups"]
    KV["Per-environment Key Vault"]
    subgraph Cluster["AKS workload (per environment)"]
      AKS["Kubernetes 1.37.1<br/>Dev: D4s_v6 · 2–5 nodes<br/>Test: D4s_v6 · 2–8 nodes<br/>Prod: D8s_v6 · 3–10 nodes"]
      Argo["ArgoCD 6.0.1<br/>Public LoadBalancer"]
      ESO["External Secrets Operator<br/>controller in external-secrets-system"]
      AppNS["Namespace: 3tirewebapp-{env}"]
      K8sSecret["postgres-credentials-from-kv<br/>Kubernetes Secret"]
      FrontSvc["Frontend Service<br/>LoadBalancer :3000"]
      Front["Frontend Deployment · 2 replicas"]
      BackSvc["Backend Service<br/>ClusterIP :8080"]
      Back["Backend Deployment · 2 replicas"]
      DB["PostgreSQL · 1 replica<br/>ClusterIP :5432 · 5Gi PVC"]
      AKS --> Argo
      FrontSvc --> Front
      BackSvc --> Back
      AppNS --> FrontSvc
      AppNS --> BackSvc
      AppNS --> DB
      KV -->|"Managed identity reads secrets"| ESO
      ESO -->|"Syncs Key Vault values"| K8sSecret
      AppNS --> K8sSecret
      K8sSecret --> Back
      K8sSecret --> DB
      Front -->|"API :8080"| BackSvc
      Back -->|"SQL :5432"| DB
    end
  end

  EnvRG --> AKS
  EnvRG --> KV
  Actions -->|"OIDC token, environment-bound"| Identity
  Identity -->|"Contributor<br/>subscription scope"| EnvRG
  Actions -->|"Terraform state via Entra ID"| State
  Identity -->|"Storage Blob Data Contributor"| State
  Actions -->|"Terraform apply"| EnvRG
  Bootstrap --> Identity
  Bootstrap --> State
  Repo -->|"GitOps source: manifest-files/3tire-configs/ · polled by ArgoCD"| Argo
```

Azure authentication uses OIDC rather than a stored Azure client secret; the PostgreSQL password is still supplied to Actions as a GitHub secret. The AKS Key Vault CSI add-on is enabled, but the application’s current secret-sync path is External Secrets Operator (ESO). The frontend and ArgoCD are exposed through LoadBalancer services; the current ArgoCD configuration allows traffic from `0.0.0.0/0`.

> **GitOps path:** dev, test, and prod point to `manifest-files/3tire-configs/`, the directory containing the manifests. GitHub Actions does not load local `.tfvars`.
>
> **Environment RBAC:** The GitHub deployment identity needs **User Access Administrator** scoped to each environment resource group so Terraform can create the AKS role assignments. Pre-create the group, grant the scoped role, and import the group into that environment's Terraform state before its first apply; avoid subscription-wide RBAC administration.

### Component Summary

| Component | Technology | Purpose |
|---|---|---|
| Infrastructure as Code | Terraform (CI uses 1.9.0) | Provisions AKS, Key Vault, networking |
| GitOps Engine | ArgoCD 6.0.1 | Syncs app manifests from Git to cluster |
| CI/CD Pipeline | GitHub Actions | Path-filtered plan/apply workflows; prod push is plan-only |
| Auth (CI/CD) | Azure OIDC | Environment-specific federated credentials; no Azure client secret |
| Secret Management | Azure Key Vault + External Secrets Operator | Syncs DB credentials into a Kubernetes Secret |
| State Backend | Azure Blob Storage | Remote Terraform state (`tfstateaksgitops`) |
| Container Runtime | AKS (Azure CNI + Azure network policy) | Kubernetes 1.37.1; dev 2–5, test 2–8, prod 3–10 nodes |

---

## Repository Structure

```
azure-aks-terraform-infra/
├── .github/
│   └── workflows/
│       ├── _terraform.yml         # Shared reusable pipeline logic
│       ├── dev.yml                # Dev trigger — auto-applies on merge
│       ├── test.yml               # Test trigger — auto-applies on merge
│       ├── prod.yml               # Prod trigger — plan only, manual apply
│       └── terraform.yml          # Deprecated stub
├── docs/
│   └── aks-gitops-architecture.drawio  # Full architecture diagram
├── bootstrap/                     # State storage + GitHub OIDC identity setup
├── dev/                           # Development environment
│   ├── main.tf                    # AKS cluster + Key Vault
│   ├── provider.tf                # Azure, Kubernetes, Helm providers
│   ├── backend.tf                 # Remote state (tfstateaksgitops)
│   ├── variables.tf               # All input variables
│   ├── outputs.tf                 # Cluster name, Key Vault URI, etc.
│   ├── kubernetes-resources.tf    # ArgoCD namespace + Helm install
│   ├── external-secrets.tf        # Key Vault External Secrets Operator integration
│   ├── terraform.tfvars           # Dev-specific values (gitignored)
│   ├── manifests/
│   │   └── argocd-app-manifest.yaml
│   └── scripts/
│       ├── deploy-argocd-app.sh
│       └── install-external-secrets.sh
├── test/                          # Test environment (same structure)
├── prod/                          # Production environment (same structure)
├── manifest-files/
│   └── 3tire-configs/             # ArgoCD watches this path
│       ├── namespace.yaml
│       ├── frontend-complete.yaml
│       ├── backend-complete.yaml
│       ├── postgres-complete.yaml
│       ├── kustomization.yaml
│       └── argocd-application.yaml
└── .gitignore                     # Excludes *.tfvars, .terraform/, tfstate
```

---

## Prerequisites

- Azure CLI (`az`) — [install guide](https://learn.microsoft.com/cli/azure/install-azure-cli)
- Terraform >= 1.5.0 — [install guide](https://developer.hashicorp.com/terraform/install)
- kubectl — [install guide](https://kubernetes.io/docs/tasks/tools/)
- Git

```bash
# Verify versions
az version
terraform version
kubectl version --client
```

---

## CI/CD Pipeline Setup (GitHub Actions + OIDC)

This repo uses OIDC for Azure authentication, so no Azure client secret is stored in GitHub. The PostgreSQL password is still supplied to the workflow as the `TF_VAR_POSTGRES_PASSWORD` GitHub secret.

### Bootstrap Azure state and GitHub OIDC

The configuration in `bootstrap/` creates the remote state storage account and container, a user-assigned managed identity, its subscription and state roles, and federated credentials for the `dev`, `test`, and `prod` GitHub Environments. Its OIDC subjects use GitHub's immutable owner and repository IDs; the defaults match this repository. When bootstrapping a fork or another repository, set `github_repository`, `github_owner_id`, and `github_repository_id` to match its claims. It does **not** create an AKS cluster. Bootstrap itself uses local Terraform state because it creates the remote backend; keep that local state file secure and backed up.

Check both the VM-family quota and total regional quota before deploying; quota availability depends on the subscription and region. Dev uses at least two `Standard_D4s_v6` system nodes (8 vCPUs), can scale to five nodes (20 vCPUs), and may need up to 24 vCPUs to allow one surge node during upgrades.

The operator needs permission to create subscription role assignments. The GitHub identity receives `Contributor` at subscription scope so it can create environment resource groups; review this broad scope before using the setup for production.

From the repository root, sign in to the intended subscription, then bootstrap the state backend and OIDC identity:

```bash
az login
az account set --subscription "<subscription-id>"

terraform -chdir=bootstrap init
terraform -chdir=bootstrap apply \
  -var="subscription_id=$(az account show --query id -o tsv)"
```

The default storage account name must be globally unique. If Azure reports that it is unavailable, choose a unique lowercase alphanumeric name with 3–24 characters, pass it with `-var="storage_account_name=<unique-name>"`, and update the `storage_account_name` value in `bootstrap/main.tf`, `dev/backend.tf`, `test/backend.tf`, and `prod/backend.tf`.

The bootstrap assigns Blob Data Contributor to the signed-in operator and GitHub identity. If the first apply gets a storage authorization error, wait for role propagation and rerun it. Bootstrap intentionally keeps its state local because this configuration creates the remote backend; keep `bootstrap/terraform.tfstate` secure and backed up, and do not commit it.

The `dev`, `test`, and `prod` environment states use the remote backend. If you chose a different storage account name, update it in all three environment backend files.

Then go to **Settings → Secrets and variables → Actions** and replace the old values with outputs from the bootstrap configuration:

| GitHub Actions secret | Bootstrap output |
|---|---|
| `AZURE_CLIENT_ID` | `terraform -chdir=bootstrap output -raw github_client_id` |
| `AZURE_TENANT_ID` | `terraform -chdir=bootstrap output -raw tenant_id` |
| `AZURE_SUBSCRIPTION_ID` | `terraform -chdir=bootstrap output -raw subscription_id` |
| `TF_VAR_POSTGRES_PASSWORD` | Create a new strong database password |

Make sure the GitHub Environments `dev`, `test`, and `prod` exist; the federated credentials trust those environment subjects. Only run the AKS workflows after the backend and secrets have been recreated.

### Pipeline Behaviour

| Trigger | What runs |
|---|---|
| Pull request to `main` (changes in `dev/**`) | `init` → `validate` → `plan` → posts plan as PR comment |
| Push/merge to `main` (changes in `dev/**`) | `init` → `validate` → `plan` → `apply` |
| Manual (`workflow_dispatch`) | Same as push to main |

---

## Local Development Setup

```bash
# 1. Clone the repo
git clone https://github.com/afkhan2021/azure-aks-terraform-infra.git
cd azure-aks-terraform-infra

# 2. Login to Azure
az login
az account set --subscription "<subscription-id>"

# 3. Create terraform.tfvars (gitignored — never commit this)
cat > dev/terraform.tfvars << 'EOF'
environment             = "dev"
location                = "northcentralus"
resource_group_name     = "aks-gitops-rg"
kubernetes_cluster_name = "aks-gitops-cluster"
node_count              = 2
vm_size                 = "Standard_D4s_v6"
kubernetes_version      = "1.37.1"
subscription_id         = "<subscription-id>"
gitops_repo_url         = "https://github.com/afkhan2021/azure-aks-terraform-infra.git"
argocd_namespace        = "argocd"
app_repo_url            = "https://github.com/afkhan2021/azure-aks-terraform-infra.git"
app_repo_path           = "manifest-files/3tire-configs"
enable_key_vault        = true
key_vault_sku           = "standard"
postgres_username       = "postgres"
postgres_password       = "YourSecurePassword!"
postgres_database       = "goalsdb"
tags = {
  Environment = "development"
  Project     = "AKS-GitOps"
  ManagedBy   = "Terraform"
}
EOF

# 4. Init and deploy
cd dev/
terraform init -reconfigure
terraform plan
terraform apply -auto-approve
```

> **Note:** Allowed Azure regions on this subscription (university policy):
> `northcentralus`, `swedencentral`, `denmarkeast`, `belgiumcentral`, `germanywestcentral`
> Do not use `eastus` — it will be rejected by policy.

---

## Multi-Environment Setup

| Environment | Location | VM Size | Nodes (auto-scale) | State Key |
|---|---|---|---|---|
| `dev` | northcentralus | Standard_D4s_v6 | 2–5 | `dev.gitops.tfstate` |
| `test` | northcentralus | Standard_D4s_v6 | 2–8 | `test.gitops.tfstate` |
| `prod` | northcentralus | Standard_D8s_v6 | 3–10 | `prod.gitops.tfstate` |

All three environments share the same storage account (`tfstateaksgitops`) with separate state keys.

```bash
# Deploy test
cd test/ && terraform init -reconfigure && terraform apply -auto-approve

# Deploy prod
cd prod/ && terraform init -reconfigure && terraform apply -auto-approve
```

---

## Post-Deployment: Access ArgoCD

```bash
# Get cluster credentials
az aks get-credentials \
  --resource-group $(cd dev && terraform output -raw resource_group_name) \
  --name $(cd dev && terraform output -raw aks_cluster_name) \
  --admin --overwrite-existing

# Get ArgoCD external IP
kubectl get svc argocd-server -n argocd

# Get ArgoCD admin password
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath="{.data.password}" | base64 -d && echo

# Login: http://<EXTERNAL-IP>  username: admin
```

---

## Post-Deployment: Access the 3-Tier App

```bash
# Port forward frontend
kubectl port-forward svc/frontend -n 3tirewebapp-dev 3000:3000
# Open: http://localhost:3000

# Port forward backend (for API testing)
kubectl port-forward svc/backend -n 3tirewebapp-dev 8080:8080
curl http://localhost:8080/health
```

### Application Components

| Tier | Service | Port | Image |
|---|---|---|---|
| Frontend | React + Express | 3000 | `itsbaivab/frontend:v2` |
| Backend | Node.js API | 8080 | `itsbaivab/backend:latest` |
| Database | PostgreSQL 15 | 5432 | `postgres:15` |

---

## Key Vault Integration

Terraform creates a Key Vault and stores these secrets automatically:

| Secret Name | Value |
|---|---|
| `postgres-username` | from `var.postgres_username` |
| `postgres-password` | from `var.postgres_password` |
| `postgres-database` | from `var.postgres_database` |
| `postgres-connection-string` | full connection URI |

The AKS CSI secrets driver mounts these into pods at runtime. No secrets are stored in Kubernetes itself.

```bash
# Verify Key Vault was created
terraform -chdir=dev output key_vault_name
terraform -chdir=dev output key_vault_uri

# Check CSI secret provider
kubectl get secretproviderclass -n 3tirewebapp-dev
```

---

## Troubleshooting

### `terraform init` fails — subscription id not specified

Select the intended subscription before initializing locally. GitHub Actions gets the subscription from `AZURE_SUBSCRIPTION_ID`.
```bash
az account set --subscription "<subscription-id>"
terraform init
```

### GitHub Actions — OIDC login fails

Check the subject claim in the error matches the federated credential:
```bash
az identity federated-credential list \
  --identity-name terraform-aks-gitops-identity \
  --resource-group terraform-identity-rg \
  --query "[].subject" -o tsv
```

### GitHub Actions — Storage 403 on `terraform init`

Role propagation can take 2–3 minutes. Re-run the workflow. If it persists:
```bash
az role assignment list \
  --assignee "$(terraform -chdir=bootstrap output -raw github_principal_id)" \
  --query "[].{Role:roleDefinitionName, Scope:scope}" -o table
```

### ArgoCD app stuck `OutOfSync`

```bash
kubectl patch application 3tirewebapp-dev -n argocd --type merge \
  --patch '{"operation":{"sync":{"syncStrategy":{"force":true}}}}'
```

### Pod stuck `ContainerCreating` (Key Vault CSI issue)

```bash
# Check CSI driver logs
kubectl logs -n kube-system -l app=secrets-store-csi-driver

# Verify Key Vault access policy is set for the kubelet identity
az keyvault show --name <kv-name> --query "properties.accessPolicies[].objectId" -o tsv
```

---

## Clean Up

```bash
# Destroy dev environment
cd dev/ && terraform destroy -auto-approve

# Or destroy all environments
for env in dev test prod; do
  cd $env && terraform destroy -auto-approve && cd ..
done

# Remove kubectl context
kubectl config delete-context <cluster-context>
```

---

## Security Notes

- `terraform.tfvars` is gitignored — never commit it. It contains the subscription ID and database password.
- The pipeline uses OIDC — no long-lived credentials are stored in GitHub.
- Key Vault has `purge_protection_enabled = false` for this dev setup. Set it to `true` for production.
- The managed identity has Contributor at subscription scope. For production, scope it to the resource group only.
