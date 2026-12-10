# AKS GitOps with Terraform and ArgoCD

**Author:** Arif Khan ([@afkhan2021](https://github.com/afkhan2021))

A GitOps setup for deploying a locally maintained static Goals app to Azure Kubernetes Service (AKS) — Terraform provisions the infrastructure, ArgoCD manages continuous deployment, and GitHub Actions automates the pipeline via OIDC authentication.

> **Current deployment status:** The dev, test, and prod environment stacks have been destroyed. No app URLs are currently live. The shared bootstrap, Terraform state storage, GitHub OIDC identity, ACR, and image are retained. Follow [Rebuild After Destroy](#rebuild-after-destroy) to deploy again.

After rebuilding an environment, get its current public app address with `kubectl get svc frontend -n 3tirewebapp-<env>` and open `http://<EXTERNAL-IP>:3000`. LoadBalancer IPs can change when a Service or cluster is recreated. The app uses HTTP without a custom domain or TLS, and goals are stored in browser `localStorage`, not centrally.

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
    ACR["Azure Container Registry<br/>Basic · ariflabsgitops.azurecr.io"]
    Identity["User-assigned identity<br/>terraform-aks-gitops-identity"]
    State["Azure Blob state<br/>dev/test/prod state keys"]
    EnvRG["Per-environment resource groups"]
    KV["Per-environment Key Vault"]
    subgraph Cluster["AKS workload (per environment)"]
      AKS["Kubernetes 1.37.1<br/>Dev: D4s_v6 · 2–5 nodes<br/>Test: D4s_v6 · 2–8 nodes<br/>Prod: D8s_v6 · 3–10 nodes"]
      Argo["ArgoCD 6.0.1<br/>Dev/test: public · Prod: ClusterIP"]
      AppNS["Namespace: 3tirewebapp-{env}"]
      FrontSvc["Static app Service<br/>LoadBalancer :3000"]
      Front["Goals app<br/>Nginx · 2 replicas"]
      AKS --> Argo
      FrontSvc --> Front
      AppNS --> FrontSvc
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
  Bootstrap --> ACR
  ACR -->|"Kubelet AcrPull role"| AKS
  Repo -->|"GitOps source: manifest-files/3tire-configs/overlays/{env} · polled by ArgoCD"| Argo
```

The app is static HTML, CSS, and JavaScript built into an Nginx image by `manifest-files/3tire-configs/base/Dockerfile`. A runtime script reads the Kubernetes namespace and displays the `dev`, `test`, or `prod` environment badge. The image is published to the shared Basic ACR, and AKS kubelet identities receive `AcrPull` access through Terraform. Goals are stored in the browser's `localStorage`, so they are not shared across browsers or devices. Key Vault and External Secrets Operator remain provisioned for other or future workloads, but this static app does not consume database secrets. The app is exposed through a LoadBalancer on port 3000. Dev and test ArgoCD use a public LoadBalancer with insecure HTTP and a `0.0.0.0/0` source range; production ArgoCD is internal (`ClusterIP`) with TLS and should be accessed using a local port-forward.

### Deployment Flow

The app image and the Azure infrastructure use separate deployment paths. Publishing an image does not run Terraform; changing Terraform configuration does not rebuild the app image.

```mermaid
flowchart TD
  subgraph App["Application delivery"]
    Source["Create or update app source"] --> Dockerfile["Create or update Dockerfile"]
    Dockerfile --> Build["Build a tagged container image locally"]
    Build --> Push["Push image to Azure Container Registry"]
    Push --> Manifest["Set the image tag in the Kustomize manifest"]
    Manifest --> Commit["Commit and push manifest change to Git"]
    Commit --> Argo["ArgoCD detects repository change"]
    Argo --> Sync["ArgoCD syncs the environment overlay"]
    Sync --> Deployment["Kubernetes Deployment rolls out Pods"]
    ACR["Azure Container Registry"] -->|"AKS kubelet identity · AcrPull"| Pull["AKS pulls the image"]
    Pull --> Deployment
    Deployment --> Service["Kubernetes Service · LoadBalancer :3000"]
  end

  subgraph Infra["Infrastructure delivery"]
    TFChange["Change dev/, test/, or prod/ Terraform"] --> PR["Pull request"]
    PR --> Check["GitHub Actions: init, format, validate, plan"]
    Check --> Merge["Merge to main"]
    Merge --> EnvChoice{"Environment"}
    EnvChoice -->|"dev or test"| AutoApply["Terraform apply"]
    EnvChoice -->|"prod push"| ProdPlan["Terraform plan only"]
    Manual["Run workflow manually"] --> ManualChoice{"Select action"}
    ManualChoice -->|"plan"| ManualPlan["Terraform plan only"]
    ManualChoice -->|"apply"| Review["GitHub prod Environment approval"]
    Review --> ProdApply["Terraform plan then apply"]
    AutoApply --> Cluster["AKS infrastructure and ArgoCD"]
    ProdApply --> Cluster
    ProdPlan --> PlanReview["Review plan; no resources applied"]
    ManualPlan --> PlanReview
  end
```

For production, first run the prod workflow with `action: plan` and review its plan. Then run it again with `action: apply`; GitHub's `prod` Environment protection rules must be approved before the job proceeds. A push to `prod/**` intentionally runs a plan only.

> **GitOps path:** each environment points ArgoCD to its own Kustomize overlay under `manifest-files/3tire-configs/overlays/`. GitHub Actions does not load local `.tfvars`.
>
> **Environment RBAC:** The GitHub deployment identity needs **User Access Administrator** scoped to each environment resource group so Terraform can create AKS role assignments. Bootstrap grants this role only on the ACR resource group; grant it separately on each environment resource group before applying that environment. For a fresh setup, pre-create the environment resource group and import it into that environment's Terraform state. Do not grant this role at subscription scope; see the RBAC 403 troubleshooting steps below.

### Component Summary

| Component | Technology | Purpose |
|---|---|---|
| Infrastructure as Code | Terraform (CI uses 1.9.0) | Provisions AKS, Key Vault, networking |
| GitOps Engine | ArgoCD 6.0.1 | Syncs app manifests from Git to cluster |
| CI/CD Pipeline | GitHub Actions | Path-filtered plan/apply workflows; prod push is plan-only |
| Auth (CI/CD) | Azure OIDC | Environment-specific federated credentials; no Azure client secret |
| Image Registry | Azure Container Registry (Basic) | Shared `ariflabsgitops.azurecr.io`; AKS pulls using managed identity |
| Secret Management | Azure Key Vault + External Secrets Operator | Existing infrastructure for other/future workloads; unused by the static app |
| State Backend | Azure Blob Storage | Remote Terraform state (`tfstateaksgitops`) |
| Application | Static HTML/CSS/JavaScript + Nginx | Goals tracker; goals persist in the current browser only |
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
├── bootstrap/                     # State storage, ACR + GitHub OIDC identity setup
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
│   └── 3tire-configs/
│       ├── base/                   # Static app source and Nginx resources
│       │   ├── index.html
│       │   ├── Dockerfile
│       │   ├── 40-environment.sh  # Generates the runtime environment badge config
│       │   ├── frontend-complete.yaml
│       │   └── kustomization.yaml
│       └── overlays/               # Environment-specific ArgoCD paths
│           ├── dev/
│           ├── test/
│           └── prod/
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

Bootstrap also creates the shared Basic ACR (`ariflabsgitops`) in its own resource group. This SKU can incur ongoing Azure charges. The registry admin account is disabled; local image pushes use your Azure CLI identity, and AKS pulls use scoped `AcrPull` role assignments.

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
| Pull request to `main` (changes under `dev/**`, `test/**`, or `prod/**`) | Matching environment workflow: `init` → `format` → `validate` → `plan`; posts plan as a PR comment |
| Push/merge to `main` (changes under `dev/**` or `test/**`) | Matching environment workflow: `init` → `format` → `validate` → `plan` → `apply` |
| Push/merge to `main` (changes under `prod/**`) | Prod workflow: `init` → `format` → `validate` → `plan` only; no automatic apply |
| Manual (`workflow_dispatch`) | Choose `plan`, `apply`, or `destroy`; production apply/destroy also require the configured GitHub Environment approval |

### Deploying Production

Production infrastructure is deliberately not applied by a push. To provision or update it:

1. Open **Actions → Prod — Terraform AKS → Run workflow** on `main`.
2. Select `plan`, run the workflow, and approve the job if the `prod` Environment requests approval.
3. Review the Terraform plan and confirm the changes are intended.
4. Run the workflow again with `apply` and approve the production Environment gate.
5. After Terraform creates AKS and ArgoCD, ArgoCD syncs `manifest-files/3tire-configs/overlays/prod`; verify the application is healthy before sharing its LoadBalancer address. Access production ArgoCD through `kubectl port-forward -n argocd svc/argocd-server 8080:443` and `https://localhost:8080`.

When deployed, production ArgoCD uses the chart's TLS defaults and an internal `ClusterIP` service; it is not exposed through a public load balancer.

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
app_repo_path           = "manifest-files/3tire-configs/overlays/dev"
enable_key_vault        = true
key_vault_sku           = "standard"
postgres_username       = "postgres"
postgres_database       = "goalsdb"
tags = {
  Environment = "development"
  Project     = "AKS-GitOps"
  ManagedBy   = "Terraform"
}
EOF
```

For local Terraform commands, provide `TF_VAR_POSTGRES_PASSWORD` through a local secret manager or your shell environment; do not put a password in `terraform.tfvars`.

Initialize and deploy the dev environment:

```bash
cd dev/
terraform init -reconfigure
terraform plan
terraform apply -auto-approve
```

> **Note:** Allowed Azure regions on this subscription (university policy):
> `northcentralus`, `swedencentral`, `denmarkeast`, `belgiumcentral`, `germanywestcentral`
> Do not use `eastus` — it will be rejected by policy.

## Build and Push the App Image

Sign in to Azure with an identity that can push to the ACR, then build and push the image from the repository root:

```bash
az acr login --name ariflabsgitops
docker build --platform linux/amd64 \
  -t ariflabsgitops.azurecr.io/arif-labs-goals:v1.0.1 \
  manifest-files/3tire-configs/base
docker push ariflabsgitops.azurecr.io/arif-labs-goals:v1.0.1
```

The Kustomize base references this immutable version tag. When publishing a new version, increment the tag in `manifest-files/3tire-configs/base/frontend-complete.yaml`, push the image, then push the manifest change so ArgoCD deploys it.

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

# Deploy prod through the protected GitHub Actions workflow instead:
# Actions → Prod — Terraform AKS → Run workflow → select "apply"
# See "Deploying Production" above; do not bypass the production approval gate.
```

---

## Post-Deployment: Access ArgoCD

```bash
# Select the target environment: dev, test, or prod
ENV=prod

# Get cluster credentials for that environment
az aks get-credentials \
  --resource-group "aks-gitops-rg-${ENV}" \
  --name "aks-gitops-cluster-${ENV}" \
  --admin --overwrite-existing

# Get ArgoCD admin password
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath="{.data.password}" | base64 --decode
echo
```

In a separate terminal, port-forward the ArgoCD server. Keep the port-forward command running:

```bash
# Dev/test ArgoCD (HTTP)
kubectl port-forward -n argocd svc/argocd-server 8080:80
# Open http://localhost:8080

# Production ArgoCD (TLS; internal ClusterIP)
kubectl port-forward -n argocd svc/argocd-server 8080:443
# Open https://localhost:8080
```

Sign in as `admin` with the password retrieved above. Dev/test ArgoCD currently have public LoadBalancers; production ArgoCD is not publicly exposed.

---

## Post-Deployment: Access the Goals App

The application is publicly available at the three URLs listed near the top of this README. To access it through a local Kubernetes port-forward instead:

```bash
# Choose the target environment: dev, test, or prod
ENV=prod
kubectl port-forward svc/frontend -n "3tirewebapp-${ENV}" 3000:3000
# Open http://localhost:3000
```

The same app is deployed in all three `3tirewebapp-{env}` namespaces. Goals are stored in the browser only; they are not shared across browsers or devices.

---

## Key Vault Integration

Terraform creates a Key Vault and stores these secrets automatically:

| Secret Name | Value |
|---|---|
| `postgres-username` | from `var.postgres_username` |
| `postgres-password` | from `var.postgres_password` |
| `postgres-database` | from `var.postgres_database` |
| `postgres-connection-string` | full connection URI |

The existing Terraform configuration and External Secrets Operator continue to manage these secrets, but the static Goals app does not consume them. The app's goals are stored only in browser `localStorage`.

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

### Terraform apply — `Microsoft.Authorization/roleAssignments/write` 403

The GitHub deployment identity has `Contributor`, which does not allow it to create role assignments. An Azure Owner or authorized access administrator must grant it `User Access Administrator` at the affected environment resource group. Keep this grant scoped to the resource group, not the subscription:

```bash
# Choose dev, test, or prod
ENV=prod
GITHUB_PRINCIPAL_ID="$(terraform -chdir=bootstrap output -raw github_principal_id)"
SUBSCRIPTION_ID="$(az account show --query id -o tsv)"

az role assignment create \
  --assignee-object-id "$GITHUB_PRINCIPAL_ID" \
  --assignee-principal-type ServicePrincipal \
  --role "User Access Administrator" \
  --scope "/subscriptions/$SUBSCRIPTION_ID/resourceGroups/aks-gitops-rg-${ENV}"
```

Wait a few minutes for role propagation, then rerun the environment's apply workflow. If an apply failed partway through, do not destroy the environment; Terraform's remote state tracks resources already created and the next apply should continue from that state.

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

Destroy each environment through its protected GitHub Actions workflow so Terraform removes its resources and updates the matching remote state:

1. Open **Actions** and select **Dev — Terraform AKS**, **Test — Terraform AKS**, or **Prod — Terraform AKS**.
2. Select **Run workflow**, branch `main`, and action `destroy`.
3. Run one environment at a time and wait for it to complete. Approve the `prod` GitHub Environment deployment when prompted.
4. Repeat for the other environments.

This removes the environment AKS clusters, Key Vaults, Argo CD, app services, and environment resource groups. The app URLs stop responding. It intentionally keeps the shared `bootstrap/` resources: the remote state storage, GitHub OIDC identity, ACR, and images. Those shared resources can continue to incur Azure charges. Do not destroy `bootstrap/` if you want to rebuild using the existing backend and registry.

### Rebuild After Destroy

The shared bootstrap, backend, GitHub secrets, and container image remain. For each environment, recreate its resource group and the scoped role needed by the GitHub identity before running the apply workflow. Destroying the resource group also removes its environment-scoped `User Access Administrator` assignment.

```bash
# Choose dev, test, or prod
ENV=dev
SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
GITHUB_PRINCIPAL_ID="$(terraform -chdir=bootstrap output -raw github_principal_id)"
RESOURCE_GROUP="aks-gitops-rg-${ENV}"

# Re-create the empty environment resource group.
az group create --name "$RESOURCE_GROUP" --location northcentralus

# Let the GitHub deployment identity create the AKS role assignments.
az role assignment create \
  --assignee-object-id "$GITHUB_PRINCIPAL_ID" \
  --assignee-principal-type ServicePrincipal \
  --role "User Access Administrator" \
  --scope "/subscriptions/$SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP"

# Reconnect to the existing remote state, then import the pre-created group.
terraform -chdir="$ENV" init -reconfigure
terraform -chdir="$ENV" import \
  -var="subscription_id=$SUBSCRIPTION_ID" \
  azurerm_resource_group.main \
  "/subscriptions/$SUBSCRIPTION_ID/resourceGroups/$RESOURCE_GROUP"
```

For local Terraform commands, make `TF_VAR_POSTGRES_PASSWORD` available through a secret manager or shell environment before importing/applying; do not put it in `terraform.tfvars`. Then open the matching GitHub Actions workflow, choose **Run workflow → `main` → `apply`**, and approve the `prod` Environment if rebuilding production. The workflow reapplies AKS, Key Vault, Argo CD, and the ACR pull permission; Argo CD then syncs the existing environment overlay and deploys the image already stored in ACR. No bootstrap rerun or image rebuild is needed unless the shared backend/registry or app image has changed.

Production Key Vault has purge protection and may remain soft-deleted after teardown. Terraform uses a random suffix for Key Vault names, so a rebuild creates a new vault rather than trying to reuse the soft-deleted name.

```bash
# Remove stale kubectl contexts after the clusters are destroyed (optional).
kubectl config get-contexts
kubectl config delete-context <cluster-context>
```

---

## Security Notes

- `terraform.tfvars` is gitignored — never commit it. It contains the subscription ID and database password.
- The pipeline uses OIDC — no long-lived credentials are stored in GitHub.
- Dev and test Key Vaults have purge protection disabled; production enables it.
- The GitHub deployment identity currently has `Contributor` at subscription scope so it can create environment resource groups. This is broad; pre-create resource groups and scope Contributor more narrowly if adopting the setup for a stricter production environment.
- Dev and test ArgoCD use public LoadBalancers with insecure HTTP and a `0.0.0.0/0` source range. Production ArgoCD is internal and uses TLS; do not expose production ArgoCD publicly.
- The Goals app itself is public over HTTP on port 3000; use an HTTPS ingress or gateway and a custom domain before treating it as a production service for sensitive data.
