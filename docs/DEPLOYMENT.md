# Deployment Guide

Complete guide for deploying {{ project_name }} to Kubernetes using {% if workload_type == "Deployment" %}a standard Deployment{% else %}Knative Serving{% endif %} and FluxCD GitOps.

> **About Template Variables**: This is a template file that uses Liquid syntax for variables like `{{ project_name }}`. During project generation with `cargo-generate`, these placeholders are replaced with your actual project values. The generated documentation will contain your specific project name instead of the template variable.

## About Project Naming

### Template Variable: `project_name`

When generating a project from this template, you'll be prompted for a `project_name`. This name is automatically normalized to follow platform-specific conventions:

- **Kubernetes Resources** ({% if workload_type == "Deployment" %}Deployments, Services{% else %}Knative Services{% endif %}, ConfigMaps, Secrets): Uses **kebab-case** (hyphens)
  - Example: `my-service`, `user-api`, `payment-processor`
  - Kubernetes DNS names require hyphens, not underscores
  
- **Rust Crate** (Cargo.toml): Uses **snake_case** (underscores)
  - Example: `my_service`, `user_api`, `payment_processor`
  - Rust convention for package names

- **Docker Images**: Uses **kebab-case** (hyphens) to match Kubernetes names
  - Example: `ghcr.io/org/my-service:latest`

**What You Input**: When running `cargo generate`, you can provide `project_name` in any format:
- `my-service` (hyphens)
- `my_service` (underscores)  
- `myservice` (single word)

**Template Normalization**: The template automatically converts your input:
- `{{ project_name | replace: "_", "-" }}` → Forces kebab-case for Kubernetes/Docker
- `{{ crate_name }}` → Automatically converted to snake_case for Rust

**Why This Matters**: Kubernetes Service names **cannot** contain underscores in their names. Using underscores will cause `ImagePullBackOff` errors because the image tag won't match the service name. The template handles this normalization automatically.

> **For Detailed Information**: Naming is normalized at generation time: Rust uses underscores, Kubernetes and Docker use hyphens. See the naming checks in `.github/workflows/naming-convention-tests.yaml` in the template repository.

## Table of Contents

- [About Project Naming](#about-project-naming)
- [Prerequisites](#prerequisites)
- [Local Testing](#local-testing)
- [Manual Kubernetes Deployment](#manual-kubernetes-deployment)
- [First Release from a Generated Project](#first-release-from-a-generated-project)
- [FluxCD GitOps Deployment](#fluxcd-gitops-deployment){% if feature_cluster_smoke %}
- [Post-Deploy Verification (Cluster Smoke)](#post-deploy-verification-cluster-smoke){% endif %}
- [Environment-Specific Deployment](#environment-specific-deployment)
- [Rollback Procedures](#rollback-procedures)
{% if workload_type == "Knative" %}
- [Traffic Splitting](#traffic-splitting)
{% endif %}
- [Monitoring Deployments](#monitoring-deployments)

---

## Prerequisites

### Required Software

| Software | Version | Purpose |
|----------|---------|---------|
| kubectl | 1.24+ | Kubernetes CLI |
{% if workload_type == "Knative" %}| Knative Serving | 1.12+ | Serverless platform |
{% endif %}
| FluxCD CLI | 2.0+ | GitOps tool |
| Docker | 20.10+ | Container build |
| helm | 3.x+ | Package manager (optional) |

### Kubernetes Cluster

**Recommended for Production**:
- EKS (AWS), GKE (Google), AKS (Azure)
- 3+ nodes for high availability
- 8+ GB RAM per node
- 50+ GB storage

**For Development/Testing**:
- Kind (Kubernetes in Docker)
- Minikube
- Local development cluster

{% if workload_type == "Knative" %}
### Install Knative Serving

```bash
# Install Knative Serving with Kourier networking
kubectl apply -f https://github.com/knative/serving/releases/download/knative-v1.12.0/serving-crds.yaml
kubectl apply -f https://github.com/knative/serving/releases/download/knative-v1.12.0/serving-core.yaml
kubectl apply -f https://github.com/knative/net-kourier/releases/download/knative-v1.12.0/kourier.yaml

# Configure Kourier as default ingress
kubectl patch configmap/config-network \
  --namespace knative-serving \
  --type merge \
  --patch '{"data":{"ingress.class":"kourier.ingress.networking.knative.dev"}}'

# Verify installation
kubectl get pods -n knative-serving
```

{% endif %}
### Install FluxCD

```bash
# Install FluxCD CLI
curl -s https://fluxcd.io/install.sh | sudo bash

# Verify installation
flux --version

# Bootstrap FluxCD in your cluster
flux bootstrap github \
  --owner=your-org \
  --repo=your-repo \
  --personal \
  --path=clusters/production
```

---

## Local Testing

Before deploying to Kubernetes, test locally:

### 1. Build Docker Image

```bash
# Build image
docker build -t {{ project_name }}:latest .

# Tag for registry
docker tag {{ project_name }}:latest {{ image_registry }}/{{ github_org }}/{{ project_name }}:v1.0.0

# Push to registry
docker push {{ image_registry }}/{{ github_org }}/{{ project_name }}:v1.0.0
```

{% if env_local %}
### 2. Test with Kind Development Environment

```bash
# Start development environment
{% if env_local %}
{% if env_local %}
make local-up
{% endif %}
{% endif %}

# Verify health
curl http://localhost:8080/health/live
curl http://localhost:8080/health/ready

# Test API
{% if feature_s3 %}
curl -X POST http://localhost:8080/api/upload \
  -H "Content-Type: application/json" \
  -d '{"key":"test.txt","data":"aGVsbG8="}'
{% else %}
curl http://localhost:8080/metrics
{% endif %}

# View logs
{% if env_local %}
{% if env_local %}
make dev-logs
{% endif %}
{% endif %}
```

### 3. Run Integration Tests

```bash
# Start development environment
{% if env_local %}
{% if env_local %}
make local-up
{% endif %}
{% endif %}

# Run tests
cargo test -- --ignored --nocapture
```
{% else %}
### 2. Run Integration Tests

```bash
cargo test
```
{% endif %}

---

## Manual Kubernetes Deployment

### Create Namespace

```bash
# Skip if target_namespace is "default" or the namespace already exists.
kubectl create namespace {{ target_namespace }}
```

{% if feature_redis or feature_s3 %}
### Create Secrets

```bash
{% if feature_redis %}# Redis connection
kubectl create secret generic {{ project_name }}-secrets \
  --from-literal=redis-url='redis://redis:6379' \
  -n {{ target_namespace }}

{% endif %}
{% if feature_s3 %}
# S3 credentials
kubectl create secret generic {{ project_name }}-s3 \
  --from-literal=aws-access-key-id='your-access-key' \
  --from-literal=aws-secret-access-key='your-secret-key' \
  -n {{ target_namespace }}
{% endif %}
```
{% else %}
### Create Secrets

No runtime secret is required by the template when Redis and S3 are disabled.
Add a Secret only if your handlers reference one.
{% endif %}

### Deploy Base Service

```bash
# Apply the base HelmRelease. Flux builds deploy/chart and resolves the ksvc
# OCI dependency from Chart.lock at reconcile time.
kubectl apply -k deploy/base -n {{ target_namespace }}

{% if workload_type == "Deployment" %}
# Wait for the Deployment and get the Service
kubectl rollout status deployment/{{ project_name }} -n {{ target_namespace }}
kubectl get deployment,service,pdb -n {{ target_namespace }}

# Test through a port-forward (or your Ingress/LoadBalancer URL)
kubectl port-forward svc/{{ project_name }} 8080:{{ workload_service_port }} -n {{ target_namespace }} &
curl http://localhost:8080/health/live
{% else %}
# Get service URL
kubectl get ksvc {{ project_name }} -n {{ target_namespace }}

# Test
export URL=$(kubectl get ksvc {{ project_name }} -n {{ target_namespace }} -o jsonpath='{.status.url}')
curl https://$URL/health/live
{% endif %}
```

{% if workload_type == "Deployment" %}
### Ingress (Deployment mode)

Set `ingress_enabled = true` at generation time, or add this to the
HelmRelease values:

```yaml
ingress:
  enabled: true
  className: "nginx"
  annotations: {}
  servicePort: 80
  hosts:
    - host: "app.example.com"
      paths:
        - path: "/"
          pathType: Prefix
  tls:
    - hosts:
        - "app.example.com"
      secretName: "app-tls"
```

`deploy/chart/templates/ingress.yaml` renders the `networking.k8s.io/v1`
Ingress. `annotations` is a pass-through map, so controller-specific timeouts
for SSE/WebSockets work without template changes. See
`docs/LONG_RUNNING_WORKLOADS.md` for examples.

{% endif %}

### Workload ServiceAccount

To run the workload under an existing Kubernetes ServiceAccount, set
`services.app.serviceAccountName` in the HelmRelease values:

```yaml
services:
  app:
    serviceAccountName: "{{ project_name | replace: "_", "-" }}-sa"
```

This works for both Knative Service and Deployment workloads; the local wrapper
chart (`deploy/chart/templates/common.yaml`) writes the value to
`spec.template.spec.serviceAccountName` on the rendered workload. Leaving the
value unset (the default) renders no field, so Kubernetes/Knative uses the
namespace's `default` ServiceAccount.

The chart does **not** create ServiceAccounts, Roles, or RoleBindings. Create
the account and any RBAC separately in the same namespace, then reference its
name here. When you generate a service-scoped ServiceAccount/RBAC (for example
with `make add-service`), point `serviceAccountName` at that generated name.
This replaces the older HelmRelease `postRenderers` JSON patch for the common
case.

---

## First Release from a Generated Project

Follow the [First Release Guide](./FIRST_RELEASE.md) for the end-to-end flow from
generation to the first Flux deploy: push `{{ default_branch }}`, push a `v0.1.0`
tag, wait for all service images (first service and added services) to be
published, confirm the tags exist, then bootstrap Flux and verify the
HelmRelease and workload. It also covers which workflow builds root versus
added-service images and common first-deploy failures.

---

## FluxCD GitOps Deployment

GitOps manages infrastructure state via Git. FluxCD syncs manifests to the cluster.

### Repository Structure

```
your-repo/
├── clusters/
│   └── production/
│       ├── flux-system/
│       │   ├── gotk-components.yaml
│       │   └── kustomization.yaml
│       └── {{ project_name }}/
│           ├── kustomization.yaml
│           └── apps.yaml
├── deploy/
│   ├── base/
│   ├── overlays/
│   └── flux/
│       ├── git-repository.yaml
│       ├── kustomization.yaml
│       └── image-repository.yaml
```

{% if env_dev or env_local or env_staging or env_prod %}
### One-command deploy (`make deploy`)

After generating and pushing the repository:

```bash
# Private repositories: create the flux-system SSH deploy-key Secret once
KUBECONFIG=/path/to/kubeconfig make git-auth

# Commit the working tree, push, and (re)apply the Flux bootstrap for an env
KUBECONFIG=/path/to/kubeconfig make deploy {% if env_staging %}staging{% elsif env_prod %}prod{% else %}dev{% endif %}
```

`make deploy <env>` commits any pending changes, pushes, then applies the GitRepository + Kustomizations for that environment — the apply is a no-op after the first run, so day-to-day it is "commit + push + reconcile". Flux then reconciles `deploy/overlays/<env>`. Enabled environments are listed in `.cargo-generate/values.toml`.
{% else %}
### Base-only project

This project was generated without a deploy environment. `deploy/base` and
`deploy/chart` remain shared assets; apply them with Flux after adding an
overlay as described in `docs/ENVIRONMENTS.md`.
{% endif %}

Generation knobs that shape this flow:

| Prompt | Effect |
|---|---|
| `git_auth_secret` | GitRepository pulls over SSH with a `secretRef`; empty keeps public HTTPS |
{% if env_dev or env_local %}
| `image_pull_secret` | Adds `imagePullSecrets` to the app image{% if env_dev or env_local %}; create the encrypted Secret from `deploy/overlays/dev/image-pull-secret.sops.yaml.example`{% endif %} |
{% endif %}
{% if env_dev or env_local %}| `custom_domain` | Adds a `ClusterDomainClaim` + `DomainMapping` (dev overlay) for the given hostname |
| `network_policy_allow_all` | Adds an allow-all NetworkPolicy to the dev namespace |
{% endif %}
| `target_namespace` | Namespace targeted by every overlay (its kustomize `namespace:` field) |
| `manage_namespace` | Renders the target `Namespace` resource in overlays (default `true`; `false` leaves the namespace cluster-managed) |
| `postgres_storage_class` | Sets `spec.storage.storageClass` on the CNPG `Cluster` (default `standard`) |
{% if feature_postgres %}| `postgres_instances_*` | Replica count per enabled environment |
{% endif %}
| `postgres_pooler` | Adds the PgBouncer `Pooler` and routes the app through `APP__POSTGRES__HOST` |

`target_namespace` is applied through each overlay's kustomize `namespace:`
field, so namespaced resources always target the configured namespace. With
`manage_namespace = true` (default) and a non-`default` `target_namespace`, each
overlay also renders `deploy/overlays/<env>/namespace.yaml`: a `Namespace`
resource labeled `kustomize.toolkit.fluxcd.io/prune: disabled` so Flux never
prunes it. Set `manage_namespace = false` when the cluster or another process
already owns the namespace; the generated `namespace.yaml` files and their
metadata are omitted (no Namespace resource and no namespace labels or
annotations are applied), while every namespaced resource still targets
{% if env_local %}
{% if env_local %}
`target_namespace`.{% if env_local %} The local Kind workflow (`make local-up` /
{% endif %}
{% endif %}
{% if env_local %}
{% if env_local %}
`make dev-restart`) creates `{{ target_namespace }}` on demand if it is missing.{% endif %}
{% endif %}
{% endif %}

{% if env_local %}
{% if env_local %}
The Kubeconfig used by `make bootstrap`/`make deploy` is `$KUBECONFIG` when set, otherwise `CLUSTER_KUBECONFIG` (defaults to `~/.kube/config`).{% if env_local %} The local Kind cluster is `make local-up` / `make local-down`;{% endif %} SOPS configuration starts from the gitignored `.sops.yaml` (copy `.sops.yaml.example`); no Secret is SOPS-encrypted in the generated tree.
{% endif %}
{% endif %}

### Step 1: Create GitRepository

```bash
# Create GitRepository source
kubectl apply -f deploy/flux/git-repository.yaml -n {{ project_name }}
```

`deploy/flux/git-repository.yaml`:
```yaml
apiVersion: source.toolkit.fluxcd.io/v1beta2
kind: GitRepository
metadata:
  name: {{ project_name }}
  namespace: {{ project_name }}
spec:
  interval: 1m
  url: https://github.com/{{ github_org }}/{{ github_repo }}
  ref:
    branch: {{ default_branch }}
  secretRef:
    name: github-token
```

### Step 2: Create Kustomization

{% if env_dev or env_local or env_staging or env_prod %}
```bash
# Bootstrap Flux to track this repo + deploy to an enabled environment
make bootstrap {% if env_prod %}production{% elsif env_staging %}staging{% else %}dev{% endif %}
```

Or apply manually per environment (for example `deploy/flux/kustomization-{% if env_prod %}prod{% elsif env_staging %}staging{% else %}dev{% endif %}.yaml`):

```bash
kubectl apply -f deploy/flux/kustomization-{% if env_prod %}prod{% elsif env_staging %}staging{% else %}dev{% endif %}.yaml
```

`deploy/flux/kustomization-{% if env_prod %}prod{% elsif env_staging %}staging{% else %}dev{% endif %}.yaml`:
```yaml
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: {{ project_name | replace: "_", "-" }}-{% if env_prod %}prod{% elsif env_staging %}staging{% else %}dev{% endif %}
  namespace: flux-system
spec:
  interval: 10m
  sourceRef:
    kind: GitRepository
    name: {{ project_name | replace: "_", "-" }}
  path: ./deploy/overlays/{% if env_prod %}prod{% elsif env_staging %}staging{% else %}dev{% endif %}
  prune: true
  timeout: 5m
  wait: true
```
{% else %}
No deploy environment is enabled in this base-only project; see `docs/ENVIRONMENTS.md`.
{% endif %}

### Step 3: Enable Image Automation

Automatically update image references when new images are pushed:

```yaml
# deploy/flux/image-repository.yaml
apiVersion: image.toolkit.fluxcd.io/v1beta2
kind: ImageRepository
metadata:
  name: {{ project_name }}
  namespace: {{ project_name }}
spec:
   image: {{ image_registry }}/{{ github_org }}/{{ project_name }}
  interval: 5m
  secretRef:
    name: registry-credentials

# deploy/flux/image-policy.yaml
apiVersion: image.toolkit.fluxcd.io/v1beta2
kind: ImagePolicy
metadata:
  name: {{ project_name }}
  namespace: {{ project_name }}
spec:
  imageRepositoryRef:
    name: {{ project_name }}
  filterTags:
    pattern: '^ts-[0-9]{14}$'
  policy:
    alphabetical:
      order: desc

# Alternative: Use the 'release' tag for stable deployments
# This tag is automatically applied by the release workflow
# deploy/flux/image-policy-release.yaml
apiVersion: image.toolkit.fluxcd.io/v1beta2
kind: ImagePolicy
metadata:
  name: {{ project_name }}-release
  namespace: {{ project_name }}
spec:
  imageRepositoryRef:
    name: {{ project_name }}
  filterTags:
    pattern: '^release$'
  policy:
    alphabetical:
      order: asc
```

**Image Policy Options:**

1. **Timestamp-based (Continuous Deployment)**: Automatically deploy every commit on the default branch
   - Pattern: `ts-[0-9]{14}` (`alphabetical: order: desc`)
   - Use case: Dev/staging environments
   - Pros: Immediate feedback, automated, chronologically sortable
   - Cons: May deploy broken builds

2. **Release tag (Stable Deployment)**: Deploy only when you create a release
   - Pattern: `release`
   - Use case: Production environments
   - Pros: Controlled, stable, tested
   - Cons: Manual release process

3. **SemVer (Version-based)**: Deploy specific semantic versions
   - Pattern: Semver range (e.g., `>=1.0.0`)
   - Use case: Production with version control
   - Pros: Explicit versioning, rollback-friendly
   - Cons: Requires version management

### Step 4: Apply Deployment

```bash
# Create FluxCD resources
kubectl apply -k deploy/flux

# Sync FluxCD
flux reconcile source git flux-system

# Verify sync
flux get kustomizations --watch
```

---

{% if feature_cluster_smoke %}
## Post-Deploy Verification (Cluster Smoke)

{% if env_local %}The local Kind suite (`make local-up`, `make dev-test`) proves the manifests render and the service works against the fakes it ships with.{% else %}The generated manifests and integration tests cover the service surface.{% endif %} It cannot prove the parts that only exist on a real cluster: ObjectBucketClaim binding to Ceph RGW, registry pulls with real credentials, {% if workload_type == "Deployment" %}Ingress/TLS setup{% else %}DNS/cert issuance for `DomainMapping`{% endif %}, admission policies, or image automation committing tags back to git.

`feature_cluster_smoke` generates `.github/workflows/smoke-deploy.yaml`, which closes that gap **without ever deploying**:

- Trigger: `workflow_run` of `CI/CD Pipeline` on `{{ default_branch }}` (post-merge) and manual `workflow_dispatch`. It is never triggered by `pull_request`, so fork code cannot reach the cluster.
- Flux stays the only deployer. The job reconciles the `{{ project_name | replace: "_", "-" }}-<env>` Kustomization, waits for the `HelmRelease` and {% if workload_type == "Deployment" %}Deployment{% else %}Knative Service{% endif %}, then asserts the running image digest equals the digest of the `sha-<commit>` tag CI just pushed.
- Endpoint checks run against the live URL: `/health/live`, `/health/ready`, `/metrics`{% if generation_profile != "minimal" %}, `/api/v1/hello`{% endif %}, plus a Postgres upsert/read-back and an S3 write/read/delete when those features are enabled.
{% if feature_s3 and feature_bucket_notifications %}
- Bucket notifications: when the `put` event is selected without a key filter, the S3 check writes an object, then the job polls `/metrics` for `bucket_notifications_received_total`. The cluster must have Rook Ceph (`CephObjectStore` + bucket StorageClass) and the `{{ kafka_managed_provider }}` operator installed. If `put` is not selected or has a key prefix/suffix, the notification assertion is skipped.
{% endif %}
- Without `SMOKE_KUBECONFIG_B64` the job is a no-op (green), so enabling the prompt before wiring a cluster breaks nothing.

The workflow targets the `{{ smoke_environment }}` GitHub environment (and the matching overlay). Protect that environment with required reviewers if the cluster is shared. When image updates are disabled, the commit-digest assertion degrades to a warning, because the deployed tag is only bumped by `make deploy`.

### Credentials and RBAC

Create a ServiceAccount with the minimum permissions and store its kubeconfig base64-encoded:

```bash
kubectl -n flux-system create serviceaccount ci-smoke

# flux-system: read + request a reconcile (patching the requestedAt
# annotation only; desired state still comes from git)
kubectl -n flux-system create role ci-smoke-flux --verb=get,list,watch,patch --resource=kustomizations.kustomize.toolkit.fluxcd.io
kubectl -n flux-system create role ci-smoke-flux-sources --verb=get,list,watch --resource=gitrepositories.source.toolkit.fluxcd.io
kubectl -n flux-system create role ci-smoke-flux-images --verb=get,list,watch,patch --resource=imageupdateautomations.image.toolkit.fluxcd.io
kubectl -n flux-system create rolebinding ci-smoke-flux \
  --role=ci-smoke-flux --serviceaccount=flux-system:ci-smoke
kubectl -n flux-system create rolebinding ci-smoke-flux-sources \
  --role=ci-smoke-flux-sources --serviceaccount=flux-system:ci-smoke
kubectl -n flux-system create rolebinding ci-smoke-flux-images \
  --role=ci-smoke-flux-images --serviceaccount=flux-system:ci-smoke

# app namespace: read the HelmRelease and the workload
kubectl -n {{ target_namespace }} create role ci-smoke-app --verb=get,list,watch \
  --resource=helmreleases.helm.toolkit.fluxcd.io{% if workload_type == "Deployment" %},deployments.apps,services{% else %},services.serving.knative.dev{% endif %}
kubectl -n {{ target_namespace }} create rolebinding ci-smoke-app \
  --role=ci-smoke-app --serviceaccount=flux-system:ci-smoke
{% if workload_type == "Deployment" %}
# Deployment smoke fallback: port-forward the Service when SMOKE_SERVICE_URL
# is not set. This needs pod read plus create on pods/portforward.
kubectl -n {{ target_namespace }} create role ci-smoke-portforward \
  --verb=get,list --resource=pods
kubectl -n {{ target_namespace }} create role ci-smoke-portforward-create \
  --verb=create --resource=pods/portforward
kubectl -n {{ target_namespace }} create rolebinding ci-smoke-portforward \
  --role=ci-smoke-portforward --serviceaccount=flux-system:ci-smoke
kubectl -n {{ target_namespace }} create rolebinding ci-smoke-portforward-create \
  --role=ci-smoke-portforward-create --serviceaccount=flux-system:ci-smoke
{% endif %}

# Token-based kubeconfig for CI
kubectl -n flux-system create token ci-smoke --duration=8760h
```

Build the kubeconfig from that token and the cluster's server/CA, then store it:

```bash
KUBECONFIG_RAW=$(base64 -w0 < ci-smoke.kubeconfig)
gh secret set SMOKE_KUBECONFIG_B64 --body "$KUBECONFIG_RAW"
```

{% if workload_type == "Deployment" %}
If the Ingress or LoadBalancer URL is not resolvable from the runner, set it as a repository variable (otherwise the smoke workflow falls back to a Service port-forward):
{% else %}
If the Knative `status.url` is not resolvable from the runner, set the public URL as a repository variable:
{% endif %}

```bash
gh variable set SMOKE_SERVICE_URL --body "https://{{ project_name | replace: '_', '-' }}.example.com"
```

### Running it

```bash
# After a merge it runs automatically; to verify on demand:
gh workflow run "Cluster Smoke" -f expected_sha="$(git rev-parse HEAD)"
```

`SMOKE_KUBECONFIG_B64` is the only required secret. Add registry credentials to the "Log in to the registry" step if you push to a private non-GHCR registry; otherwise the workflow warns and skips the digest assertion while still checking the endpoints.

To disable the workflow, remove `.github/workflows/smoke-deploy.yaml` (or generate without `feature_cluster_smoke`).

---
{% endif %}

## Environment-Specific Deployment

{% if workload_type == "Deployment" %}
> The examples below are the original Knative-style snippets. In this project
> the generated environment overlays patch `services.app.workload.replicas`
> instead of Knative autoscaling annotations; treat the snippets as
> illustrative only.

{% endif %}
{% if env_dev or env_local %}
### Development

```bash
# Deploy to development namespace
{% if env_dev or env_local %}
{% if env_dev or env_local %}
kubectl apply -k deploy/overlays/dev -n {{ project_name }}-dev
{% endif %}
{% endif %}

# Configuration:
# - Min 1 replica (no scale-to-zero)
# - Debug logging
# - RustFS for storage
{% if feature_s3 %}# - Lower resource limits{% endif %}
```

{% if env_dev or env_local %}
{% if env_dev or env_local %}
`deploy/overlays/dev/kustomization.yaml`:
{% endif %}
{% endif %}
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: {{ project_name }}-dev
resources:
  - ../../base

patchesStrategicMerge:
- |-
  apiVersion: serving.knative.dev/v1
  kind: Service
  metadata:
    name: {{ project_name }}
  spec:
    template:
      metadata:
        annotations:
          autoscaling.knative.dev/minScale: "1"
          autoscaling.knative.dev/maxScale: "10"
          autoscaling.knative.dev/target: "10"
      spec:
        containerConcurrency: 10
```
{% endif %}
{% if env_staging %}
### Staging

```bash
# Deploy to staging namespace
{% if env_staging %}
{% if env_staging %}
kubectl apply -k deploy/overlays/staging -n {{ project_name }}-staging
{% endif %}
{% endif %}

# Configuration:
# - 2-20 replicas
# - Info logging
# - AWS S3 storage
# - Higher resource limits
```

{% if env_staging %}
{% if env_staging %}
`deploy/overlays/staging/kustomization.yaml`:
{% endif %}
{% endif %}
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: {{ project_name }}-staging
resources:
  - ../../base

patches:
- patch: |-
    apiVersion: serving.knative.dev/v1
    kind: Service
    metadata:
      name: {{ project_name }}
    spec:
      template:
        metadata:
          annotations:
            autoscaling.knative.dev/minScale: "2"
            autoscaling.knative.dev/maxScale: "20"
            autoscaling.knative.dev/targetUtilizationPercentage: "70"
        spec:
          template:
            spec:
              containers:
              - name: user-container
                env:
                - name: APP__TELEMETRY__LOG_LEVEL
                  value: "info"
                - name: APP_ENV
                  value: "staging"
  target:
    kind: Service
    name: {{ project_name }}
```
{% endif %}
{% if env_prod %}
### Production

```bash
# Deploy to production namespace
{% if env_prod %}
{% if env_prod %}
kubectl apply -k deploy/overlays/prod -n {{ project_name }}-prod
{% endif %}
{% endif %}

# Configuration:
# - 5-100 replicas
# - Warn logging
# - AWS S3 with high availability
# - Production secrets via External Secrets
```

{% if env_prod %}
{% if env_prod %}
`deploy/overlays/prod/kustomization.yaml`:
{% endif %}
{% endif %}
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: {{ project_name }}-prod
resources:
  - ../../base

patches:
- patch: |-
    apiVersion: serving.knative.dev/v1
    kind: Service
    metadata:
      name: {{ project_name }}
    spec:
      template:
        metadata:
          annotations:
            autoscaling.knative.dev/minScale: "5"
            autoscaling.knative.dev/maxScale: "100"
            autoscaling.knative.dev/targetUtilizationPercentage: "80"
        spec:
          template:
            spec:
              containers:
              - name: user-container
                env:
                - name: APP__TELEMETRY__LOG_LEVEL
                  value: "warn"
                - name: APP_ENV
                  value: "production"
                resources:
                  limits:
                    memory: "1Gi"
                    cpu: "1000m"
                  requests:
                    memory: "512Mi"
                    cpu: "500m"
  target:
    kind: Service
    name: {{ project_name }}

secretGenerator:
- name: {{ project_name }}-secrets
  envs:
  - .env.production
```
{% endif %}
{% if env_dev == false and env_local == false and env_staging == false and env_prod == false %}
No environment overlays are generated in this base-only project.
{% endif %}

---

## Rollback Procedures

{% if workload_type == "Deployment" %}
### Option 1: Manual Deployment Rollback (temporary)

```bash
# List ReplicaSets and revisions
kubectl get rs -n {{ project_name }}

# Temporarily roll back to the previous ReplicaSet (Flux will reconcile the
# Git state again, so use a Git revert for a permanent rollback)
kubectl rollout undo deployment/{{ project_name }} -n {{ project_name }}
```
{% else %}
### Option 1: Manual Revision Rollback

```bash
# List revisions
kubectl revisions list -n {{ project_name }}

# Rollback to previous revision
kubectl rollout undo service/{{ project_name }} -n {{ project_name }}

# Rollback to specific revision
kubectl set traffic {{ project_name }} \
  --revision={{ project_name }}-00001 \
  --percent=100 \
  -n {{ project_name }}
```
{% endif %}

### Option 2: Git Rollback (GitOps)

```bash
# Revert commit
git revert <commit-hash>

# Push to trigger FluxCD sync
git push origin {{ default_branch }}

# Verify new revision deployed
flux get kustomizations -n {{ project_name }}
```

{% if workload_type == "Knative" %}
### Option 3: Canary Rollback

If using canary deployment:

```bash
# Shift all traffic back to stable
kubectl set traffic {{ project_name }} \
  --revision={{ project_name }}-stable \
  --percent=100 \
  -n {{ project_name }}
```
{% else %}
> Flagger canary rollback is not available in Deployment mode. Use the Git
> rollback above; Flux reconciles the previous ReplicaSet.
{% endif %}

---

{% if workload_type == "Knative" %}
## Traffic Splitting

Knative supports traffic splitting between revisions for canary deployments.

### Example: 10% Traffic to New Version

```bash
# Deploy new version
kubectl set image service/{{ project_name }} \
  user-container={{ image_registry }}/{{ github_org }}/{{ project_name }}:v2.0.0 \
  -n {{ project_name }}

# Split traffic: 90% v1, 10% v2
kubectl set traffic {{ project_name }} \
  --revision={{ project_name }}-00001=90 \
  --revision={{ project_name }}-00002=10 \
  -n {{ project_name }}

# Monitor traffic split
kubectl describe ksvc {{ project_name }} -n {{ project_name }}
```

### Gradual Rollout

```bash
# 10%
kubectl set traffic {{ project_name }} \
  --revision={{ project_name }}-00001=90 \
  --revision={{ project_name }}-00002=10

# Wait and monitor (e.g., check error rates in Prometheus)
# Then increase to 25%
kubectl set traffic {{ project_name }} \
  --revision={{ project_name }}-00001=75 \
  --revision={{ project_name }}-00002=25

# 50%
kubectl set traffic {{ project_name }} \
  --revision={{ project_name }}-00001=50 \
  --revision={{ project_name }}-00002=50

# 100% to new version
kubectl set traffic {{ project_name }} \
  --revision={{ project_name }}-00002=100
```

### Blue-Green Deployment

```bash
# Create blue (current) revision
kubectl set traffic {{ project_name }} \
  --revision={{ project_name }}-00001=100

# Deploy green (new) revision
{% if env_dev or env_local or env_staging or env_prod %}kubectl apply -f deploy/overlays/{% if env_prod %}prod{% elsif env_staging %}staging{% else %}dev{% endif %} -n {{ project_name }}{% endif %}

# Shift all traffic to green
kubectl set traffic {{ project_name }} \
  --revision={{ project_name }}-00002=100

# Keep blue for rollback
# Delete blue later after verification
```

{% endif %}

---

## Monitoring Deployments

### Check Service Status

```bash
{% if workload_type == "Deployment" %}
# Get Service and Deployment
kubectl get deployment,service,pdb {{ project_name }} -n {{ project_name }}

# Get details
kubectl describe deployment {{ project_name }} -n {{ project_name }}

# Get pods
kubectl get pods -n {{ project_name }} -l app.kubernetes.io/name={{ project_name }}
{% else %}
# Get service URL
kubectl get ksvc {{ project_name }} -n {{ project_name }}

# Get service details
kubectl describe ksvc {{ project_name }} -n {{ project_name }}

# Get pods
kubectl get pods -n {{ project_name }} -l serving.knative.dev/service={{ project_name }}

# Get revisions
kubectl revisions list -n {{ project_name }}
{% endif %}
```

### Check FluxCD Status

```bash
# Get FluxCD sources
flux get sources git -n {{ project_name }}

# Get FluxCD kustomizations
flux get kustomizations -n {{ project_name }}

# Sync manually
flux reconcile kustomization {{ project_name }} -n {{ project_name }}

# Get conditions
flux get kustomizations -n {{ project_name }} --watch
```

### View Logs

```bash
# Service logs
kubectl logs -f -n {{ project_name }} deployment/{{ project_name }}

# Specific pod
kubectl logs -f -n {{ project_name }} <pod-name>

# Previous revision logs
kubectl logs -f -n {{ project_name }} deployment/{{ project_name }} --previous

{% if workload_type == "Knative" %}
# Knative serving logs
kubectl logs -n knative-serving deployment/controller
kubectl logs -n knative-serving deployment/autoscaler
{% endif %}
```

---

## CI/CD Pipeline

### Continuous Integration (CI)

The CI workflow runs on every push to `{{ default_branch }}` and on pull
requests targeting it:

```yaml
# .github/workflows/ci.yaml
name: CI/CD Pipeline

on:
  push:
    branches: [{{ default_branch }}]
  pull_request:
    branches: [{{ default_branch }}]

jobs:
  lint:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Install Rust
        uses: dtolnay/rust-toolchain@stable
      - name: Run Clippy
        run: cargo clippy --all-targets -- -D warnings
  
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Run tests
        run: cargo test --all-features
  
  build:
    needs: [lint, test]
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Build and push Docker image
        uses: docker/build-push-action@v7
        with:
          push: true
          tags: |
            {% raw %}${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}:sha-${{ github.sha }}{% endraw %}
            {% raw %}${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}:latest{% endraw %}
```

### Release Workflow

The release workflow is triggered when you push a Git tag (e.g., `v1.0.0`):

```yaml
# .github/workflows/release.yaml
name: Release

on:
  push:
    tags:
      - 'v*'

jobs:
  create-release:
    runs-on: ubuntu-latest
    steps:
      - name: Create GitHub Release
        uses: softprops/action-gh-release@v2
        with:
          tag_name: {% raw %}${{ github.ref }}{% endraw %}
          name: Release {% raw %}${{ github.ref }}{% endraw %}
  
  build-release:
    needs: create-release
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - name: Build and push release image
        uses: docker/build-push-action@v7
        with:
          push: true
          tags: |
            {{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}:{% raw %}${{ github.ref_name }}{% endraw %}
            {{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}:release
            {{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}:ts-{% raw %}{{date 'YYYYMMDDHHmmss'}}{% endraw %}
          build-args: |
            RUST_BASE_IMAGE_TAG=release
```

**Creating a Release:**

```bash
# Tag your commit
git tag -a v1.0.0 -m "Release version 1.0.0"

# Push the tag to trigger the release workflow
git push origin v1.0.0

# The release workflow will:
# 1. Create a GitHub release
# 2. Build a Docker image with Rust 'release' base image if available
# 3. Tag the image with version (1.0.0) and 'release'
# 4. Run security scans
```

**Base Image Policy:**

The release workflow uses a policy-driven approach for selecting Rust base images:

- **Development builds**: Use versioned Rust image (e.g., `rust:1.94-slim`)
- **Release builds**: Prefer `rust:release` tag if available, otherwise fall back to versioned tag
- **Benefits**: 
  - Stable, tested Rust versions for releases
  - Reproducible builds across environments
  - Security patches applied to release images

### FluxCD Integration

Once images are pushed, FluxCD can automatically deploy them based on your ImagePolicy:

```bash
# Deploy using the 'release' tag (recommended for production)
kubectl apply -f - <<EOF
apiVersion: image.toolkit.fluxcd.io/v1beta2
kind: ImagePolicy
metadata:
  name: {{ project_name }}-release
  namespace: flux-system
spec:
  imageRepositoryRef:
    name: {{ project_name }}
  filterTags:
    pattern: '^release$'
EOF

# Deploy using semver (alternative for version-controlled deployments)
kubectl apply -f - <<EOF
apiVersion: image.toolkit.fluxcd.io/v1beta2
kind: ImagePolicy
metadata:
  name: {{ project_name }}-semver
  namespace: flux-system
spec:
  imageRepositoryRef:
    name: {{ project_name }}
  policy:
    semver:
      range: ">=1.0.0"
EOF
```

---

## Troubleshooting Deployments

{% if workload_type == "Deployment" %}
### Deployment Not Ready

```bash
# Describe the Deployment
kubectl describe deployment {{ project_name }} -n {{ project_name }}

# Check rollout status
kubectl rollout status deployment/{{ project_name }} -n {{ project_name }} --timeout=60s

# Check pods and events
kubectl get pods -n {{ project_name }} -l app.kubernetes.io/name={{ project_name }}
kubectl get events -n {{ project_name }} --sort-by=.lastTimestamp | tail -20
```
{% else %}
### Service Not Ready

```bash
# Describe service
kubectl describe ksvc {{ project_name }} -n {{ project_name }}

# Check conditions
kubectl get ksvc {{ project_name }} -n {{ project_name }} -o jsonpath='{.status.conditions[*]}' | jq
```
{% endif %}

Common issues:
- **ImagePullBackOff**: check image registry credentials.
- **CrashLoopBackOff**: check application logs.
- **ConfigMissing**: check ConfigMaps and Secrets exist.

### Pods Not Starting

```bash
# Check pod status
kubectl get pods -n {{ project_name }}

# Get pod events
kubectl describe pod <pod-name> -n {{ project_name }}

# Check pod logs
kubectl logs <pod-name> -n {{ project_name }}

# Common issues:
# - OOMKilled: Increase memory limits
# - FailedScheduling: Check node resources
# - ContainerCreating: Check image pull progress
```

### FluxCD Not Syncing

```bash
# Get FluxCD logs
kubectl logs -n flux-system deployment/source-controller
kubectl logs -n flux-system deployment/kustomize-controller

# Check GitRepository status
kubectl get gitrepository -n {{ project_name }}

# Check Kustomization status
kubectl get kustomization -n {{ project_name }}

# Reconcile manually
flux reconcile source git flux-system
flux reconcile kustomization {{ project_name }} -n {{ project_name }}
```

---

## Security Best Practices

1. **Use Secrets for Credentials**:
   ```yaml
   env:
   - name: AWS_ACCESS_KEY_ID
     valueFrom:
       secretKeyRef:
         name: {{ project_name }}-secrets
         key: aws-access-key-id
   ```

2. **Enable RBAC**:
   ```yaml
   apiVersion: v1
   kind: ServiceAccount
   metadata:
     name: {{ project_name }}
   ---
   apiVersion: rbac.authorization.k8s.io/v1
   kind: Role
   rules:
   - apiGroups: [""]
     resources: ["configmaps", "secrets"]
     verbs: ["get", "list"]
   ```

3. **Network Policies**:
   ```yaml
   apiVersion: networking.k8s.io/v1
   kind: NetworkPolicy
   metadata:
     name: {{ project_name }}
   spec:
     podSelector:
       matchLabels:
         {% if workload_type == "Deployment" %}app.kubernetes.io/name: {{ project_name | replace: "_", "-" }}{% else %}serving.knative.dev/service: {{ project_name }}{% endif %}
     policyTypes:
     - Ingress
     - Egress
   ```

4. **Image Vulnerability Scanning**:
   ```yaml
   - name: Run Trivy
     run: trivy image --severity HIGH,CRITICAL {% raw %}${{ secrets.REGISTRY }}/{% endraw %}{{ project_name }}:{% raw %}${{ github.sha }}{% endraw %}
   ```

See `docs/SECURITY.md` for complete security guidance.

---

## Next Steps

- **Configuration**: See `docs/CONFIGURATION.md` for environment-specific config
- **Monitoring**: See `docs/MONITORING.md` for observability
- **Troubleshooting**: See `docs/TROUBLESHOOTING.md` for deployment issues
- **Security**: See `docs/SECURITY.md` for hardening
