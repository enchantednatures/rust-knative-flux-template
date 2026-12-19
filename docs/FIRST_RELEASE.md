# First Release Guide

This guide walks a freshly generated project from local generation to its first
successful Flux deployment. The expected order is:

1. Push `{{ default_branch }}` so CI builds the first-service image.
2. Push a `v0.1.0` tag so the Release workflow builds images for every service
   (the first service and any added `services/<slug>` workspaces).
3. Confirm those images exist in the registry.
4. Bootstrap Flux and verify the HelmRelease and workload.

Flux is the only deployer; CI never applies manifests.

## Prerequisites

- The repository exists at `{{ github_org }}/{{ github_repo }}`, its default
  branch is `{{ default_branch }}`, and the registry
  `{{ image_registry }}` is writable by GitHub Actions (the generated workflows
  log in with `GITHUB_TOKEN`; configure registry credentials in the workflows
  for other registries).
- A cluster with `kubectl`, the Flux CLI, and Flux controllers installed. The
  kubeconfig used by `make bootstrap`/`make deploy` is `$KUBECONFIG`, falling
  back to `CLUSTER_KUBECONFIG` (default `~/.kube/config`).
{% if workload_type == "Knative" %}
- Knative Serving installed in the cluster.
{% endif %}
{% if feature_postgres %}
- A Ceph RGW bucket provisioner (Rook CRDs plus the
  `{{ ceph_bucket_storage_class }}` StorageClass) and a `sops-age` Secret in
  `flux-system` for the Flux Kustomization's SOPS decryption. Flux installs the
  CloudNativePG operator from `deploy/infrastructure/cnpg-operator`.
{% endif %}
{% if feature_s3 %}{% unless feature_postgres %}
- A Ceph RGW bucket provisioner (Rook CRDs plus the
  `{{ ceph_bucket_storage_class }}` StorageClass).
{% endunless %}{% endif %}
{% if event_source_kafka and kafka_managed_cluster %}
- The {{ kafka_managed_provider }} operator for the chart-managed Kafka cluster.
{% endif %}
{% if feature_flagger and workload_type == "Knative" %}
- Prometheus reachable from the cluster at the configured canary gate URLs.
{% endif %}
{% if feature_gha_runner %}
- The Actions Runner Controller and `github-auth-secret` in
  `actions-runner-system`.
{% endif %}
{% if git_auth_secret != "" %}
- Private repository: run `make git-auth` once per cluster to create the
  `flux-system` deploy-key Secret before bootstrapping.
{% endif %}
{% if image_pull_secret != "" %}
- A registry pull Secret named `{{ image_pull_secret }}` in the target
  namespace (see `deploy/overlays/dev/image-pull-secret.sops.yaml.example`).
{% endif %}

## Which workflow builds which image

| Service | Image repository | Built by | Tags pushed |
|---|---|---|---|
| First service (`{{ project_name | replace: "_", "-" }}`) | `{{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}` | CI on push to `{{ default_branch }}` (`CI/CD Pipeline` -> `Build & Push`) and on `v*` tags (`Release` -> `Build Release Image ({{ project_name | replace: "_", "-" }})`) | CI: `latest`, `{{ default_branch }}`, `sha-<7>`, `ts-<timestamp>`; Release: `<version>` (`0.1.0`), `<major>.<minor>`, `<major>`, `release`, `sha-<7>` |
| Added service `<slug>` (`services/<slug>`) | `{{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}-<slug>` | Release only (`Release` -> `Discover Services` then `Build Release Image (<slug>)`) | Release: `<version>` (`0.1.0`), `<major>.<minor>`, `<major>`, `release`, `sha-<7>` |

Key details:

- `.github/workflows/ci.yaml` (`CI/CD Pipeline`) triggers on pushes to
  `{{ default_branch }}` and on pull requests. Its `Build & Push` job is skipped
  for pull requests and builds **only the first service**. It never builds
  `services/<slug>` images.
- `.github/workflows/release.yaml` (`Release`) triggers only on `v*` tags. It
  discovers every workspace service with `scripts/list-services.sh` and builds
  one image per service in a matrix. Added-service images therefore do not exist
  until the first `v*` tag is pushed.
- The Release workflow pushes `release`, the version without the leading `v`
  (`v0.1.0` becomes `0.1.0`), and `sha-<7>`. It does **not** push `latest`.
  Only CI pushes `latest`, and only for the first service on
  `{{ default_branch }}`.
- `CI/CD Pipeline` publishes the first-service image under
  `{{ image_registry }}/{% raw %}${{ github.repository }}{% endraw %}` (the
  workflow's `REGISTRY`/`IMAGE_NAME` env), while Flux expects
  `{{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}`.
  Keep the GitHub repository named `{{ project_name | replace: "_", "-" }}`
  (this project was generated with `github_repo={{ github_repo }}`), or update
  `IMAGE_NAME` in `.github/workflows/ci.yaml` and the HelmRelease/ImageRepository
  image repositories to match.

{% if enable_image_updates %}
This project has `enable_image_updates=true`. Flux ships
`deploy/flux/image-repository.yaml`, `deploy/flux/image-policy.yaml`, and
`deploy/flux/image-update-automation.yaml`. The ImagePolicy selects the newest
`sha-<7>` tag, and `ImageUpdateAutomation` commits the selected tag back to
`{{ default_branch }}`. Each added service also needs its
ImageRepository/ImagePolicy pair registered in
`deploy/flux/config/<env>/kustomization.yaml`; `make add-service` does this
automatically.
{% else %}
This project has `enable_image_updates=false`, so the image automation resources
are not generated and the HelmRelease `tag:` values stay literal. Because the
base HelmRelease uses `tag: "latest"` and Release does not push `latest`, added
services must have their tag pinned to a published tag (`release` or `0.1.0`)
before Flux deploys them.
{% endif %}

## Step 1: Push the default branch

```bash
git add -A
git commit -m "chore: initial generated project" || true
git branch -M {{ default_branch }}
git remote add origin https://github.com/{{ github_org }}/{{ github_repo }}.git
git push -u origin {{ default_branch }}
```

## Step 2: Wait for CI and verify the first-service image

The `CI/CD Pipeline` runs `Lint & Format`, `Test`, then `Build & Push` (and
`Security Scan`). Watch it and confirm the first-service image exists:

```bash
gh run list --workflow ci.yaml --limit 5
gh run watch <run-id> --exit-status

# Requires `docker login` for private registries.
docker buildx imagetools inspect \
  {{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}:latest
```

The same commit is also tagged `sha-<short-7>` (for example
`sha-a1b2c3d`), matching `git rev-parse --short=7 HEAD`.

## Step 3: Tag the first release and verify all service images

A release tag is required before any added-service image exists. Tag the commit
you want to deploy:

```bash
git tag -a v0.1.0 -m "Release v0.1.0"
git push origin v0.1.0

gh run list --workflow release.yaml --limit 5
gh run watch <run-id> --exit-status
```

The `Release` workflow runs `Discover Services`, `Create Release`, and one
`Build Release Image (<service>)` job per service. List the discovered services,
then verify each image:

```bash
bash scripts/list-services.sh

# First service
docker buildx imagetools inspect \
  {{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}:release

# Each added service <slug>
docker buildx imagetools inspect \
  {{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}-<slug>:release
```

Expect the same tags on each image: `0.1.0`, `0.1`, `0`, `release`, and
`sha-<7>`. Do not wait for `:latest` on an added-service image.

## Step 4: Make sure the HelmRelease tag exists

Before Flux reconciles:

- **First service:** `deploy/base/helmrelease.yaml` uses `tag: "latest"`, which
  CI pushed in Step 2. Optionally pin it to `release` or `0.1.0` for an immutable
  deployment (required if your cluster rejects `:latest`).
- **Added services:**
{% if enable_image_updates %}
  Flux reads the `sha-<7>` tags published by Release through the service's
  `ImageRepository`/`ImagePolicy`, and `ImageUpdateAutomation` rewrites the
  HelmRelease marker to a pinned tag. If you need pods running before that
  commit lands, pin the tag to `release` or `0.1.0` first. Ensure
  `{{ default_branch }}` is not branch-protected against the Flux automation
  commit and that the ImageRepository can read the registry package.
{% else %}
  Pin each `services/<slug>/deploy/base/helmrelease.yaml` tag to a tag that
  actually exists, for example:

  ```yaml
  image:
    repository: "{{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}-<slug>"
    tag: "release"
  ```

  Commit and push the change. Alternatively, enable image updates and let Flux
  select the `sha-<7>` tag.
{% endif %}

## Step 5: Bootstrap Flux

Use `staging` or `prod` for a real cluster. The generated `dev` overlay points
at the local Kind registry (`kind-registry-dev:5000/...:dev`) and is meant for
`make local-up`, not published registry images. If you use `dev` on a real
cluster, patch its image repository/tag first.

```bash
# Private repositories only (when git_auth_secret was configured)
make git-auth

# First run: apply the GitRepository + Kustomizations (and operators)
KUBECONFIG=/path/to/kubeconfig make bootstrap staging

# Later: commit, push, and re-apply the Flux bootstrap
KUBECONFIG=/path/to/kubeconfig make deploy staging
```

`make bootstrap <env>` applies `deploy/flux/git-repository.yaml` and renders
`deploy/flux/config/<env>`; Flux then reconciles `deploy/overlays/<env>`.

## Step 6: Verify the deployment

```bash
# Flux source and reconciliation
kubectl -n flux-system get gitrepository {{ project_name | replace: "_", "-" }}
flux -n flux-system get kustomizations --watch
flux -n flux-system reconcile source git {{ project_name | replace: "_", "-" }}
flux -n flux-system reconcile kustomization {{ project_name | replace: "_", "-" }}-staging

# HelmRelease and workload (added services are HelmReleases named <slug>)
kubectl -n {{ target_namespace }} get helmrelease {{ project_name | replace: "_", "-" }} --watch
kubectl -n {{ target_namespace }} describe helmrelease {{ project_name | replace: "_", "-" }}
{% if workload_type == "Deployment" %}
kubectl -n {{ target_namespace }} get deployment,service,pdb,pods
kubectl -n {{ target_namespace }} get deployment {{ project_name | replace: "_", "-" }} \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
{% else %}
kubectl -n {{ target_namespace }} get ksvc,pods
kubectl -n {{ target_namespace }} get ksvc {{ project_name | replace: "_", "-" }} \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
{% endif %}
```

The image printed by the last command must be a tag or digest pushed in Step 2
or Step 3. For added services, check the same resources named `<slug>`.
{% if feature_cluster_smoke %}

If `feature_cluster_smoke` is enabled, the `Cluster Smoke` workflow runs after
`CI/CD Pipeline` on `{{ default_branch }}` once `SMOKE_KUBECONFIG_B64` is set;
see `docs/DEPLOYMENT.md` for the RBAC and secret setup.
{% endif %}

## Common failure modes

- **Added service stuck in `ImagePullBackOff` / `manifest unknown`**: its image
  is only built by the `Release` workflow on a `v*` tag, and Release never
  pushes `:latest`. Check the `Build Release Image (<slug>)` matrix job, then
  pin the service tag to `release`/`0.1.0` or enable image updates and let Flux
  pin `sha-<7>`.
- **First-service pull fails after a green CI run**: the GitHub repository path
  differs from the project slug (`github_repo` vs `project_name`), the image is
  private without `image_pull_secret`, or the `Build & Push` job was skipped
  because the run was a pull request.
- **`GitRepository` cannot clone**: private repository without `make git-auth` /
  the configured `git_auth_secret`, or `deploy/flux/git-repository.yaml` points
  at a different branch than `{{ default_branch }}`.
- **Flux Kustomization or HelmRelease not ready**: a cluster prerequisite is
  missing (Ceph RGW bucket provisioner or StorageClass, managed Kafka operator,
  Prometheus for Flagger, ARC controller, `sops-age` Secret, or the namespace's
  image pull Secret). Check
  `kubectl -n {{ target_namespace }} describe helmrelease <name>` and the
  source/kustomize controller logs in `flux-system`.
- **Image automation did not update a tag**: no `release` or `sha-<7>` tag was
  pushed yet (a PR run does not publish), `ImageRepository` cannot read the
  package, or branch protection blocks `ImageUpdateAutomation`'s push. The
  automation runs on a 5-minute interval and commits to `{{ default_branch }}`.
- **`dev` overlay cannot pull images**: it is patched to
  `kind-registry-dev:5000/...:dev` for local Kind. Use `staging`/`prod` for
  registry images or patch the overlay.
