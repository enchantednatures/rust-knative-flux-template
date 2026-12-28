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
- Local tools: `kubectl`, the Flux CLI, `kustomize` (used by `make bootstrap`),
  `cargo`/Rust toolchain and `python3` (used by `scripts/list-services.sh`),
  and `gh`/`docker buildx` if you follow the verification commands below.
  Private repositories also need `yq` and `ssh-keyscan` (openssh-client) for
  `make git-auth`.
- A cluster with `kubectl`, the Flux CLI, and Flux controllers installed. The
  kubeconfig used by `make bootstrap`/`make deploy`/`make git-auth` is
  `$KUBECONFIG`, falling back to `CLUSTER_KUBECONFIG` (default `~/.kube/config`).
- A `{{ project_name | replace: "_", "-" }}-secrets` Secret in
  `{{ target_namespace }}` containing the key `redis-url`, pointing at a Redis
  instance reachable from the cluster. The base HelmRelease always references
  it{% if env_local %} (the local Kind flow substitutes an in-cluster Redis URL
  instead){% endif %}.
  Create the namespace (unless it already exists) and the Secret before
  bootstrapping:

  ```bash
  kubectl create namespace {{ target_namespace }} --dry-run=client -o yaml | kubectl apply -f -
  kubectl -n {{ target_namespace }} create secret generic {{ project_name | replace: "_", "-" }}-secrets \
    --from-literal=redis-url='redis://<redis-host>:6379'
  ```
{% if workload_type == "Knative" %}
- Knative Serving installed in the cluster.
{% endif %}
{% if feature_postgres %}
- A Ceph RGW bucket provisioner (Rook CRDs plus the
  `{{ ceph_bucket_storage_class }}` StorageClass), a StorageClass
  `{{ postgres_storage_class }}` for the PostgreSQL PVCs, and a `sops-age`
  Secret in `flux-system` for the Flux Kustomization's SOPS decryption. Flux
  installs the CloudNativePG operator from `deploy/infrastructure/cnpg-operator`.
{% endif %}
{% if feature_s3 %}{% unless feature_postgres %}
- A Ceph RGW bucket provisioner (Rook CRDs plus the
  `{{ ceph_bucket_storage_class }}` StorageClass).
{% endunless %}{% endif %}
{% if event_source_kafka and workload_type == "Knative" %}
- Knative Eventing and the Knative Kafka controller (`KafkaSource`, and the
  Kafka `Broker`/`Trigger` when managed) installed in the cluster.
{% if kafka_managed_cluster %}
- The {{ kafka_managed_provider }} operator for the chart-managed Kafka cluster,
  and a StorageClass `{{ kafka_storage_class }}` for its broker PVCs (empty
  means the cluster default).
{% else %}
- An external Kafka broker reachable at the configured bootstrap servers
  (`{{ kafka_bootstrap_servers_staging }}` for staging,
  `{{ kafka_bootstrap_servers_prod }}` for prod).
{% endif %}
{% endif %}
{% if feature_kafka %}
{% if event_source_kafka and kafka_managed_cluster and workload_type == "Knative" %}{% else %}
- A Kafka broker reachable from the cluster at `{{ kafka_broker_url }}` (or
  override `APP__KAFKA__BROKER_URL` in the deployment). Kafka publishing is
  enabled, so `/health/ready` checks broker connectivity and pods stay
  not-ready without one.
{% endif %}
{% endif %}
{% if feature_grafana_dashboards and event_source_kafka and kafka_managed_cluster and kafka_managed_provider != "strimzi" and workload_type == "Knative" %}
- Prometheus Operator CRDs (`ServiceMonitor`/`PodMonitor`) for the
  dashboard-enabled Redpanda cluster's `monitoring.coreos.com` resources.
{% endif %}
{% if feature_s3 and event_source_kafka and kafka_managed_cluster and workload_type == "Knative" %}
{% if feature_bucket_notifications %}
- Rook Ceph >= 1.18 with a `CephObjectStore` named
  `{{ ceph_object_store_name }}` in namespace `{{ ceph_object_store_namespace }}`,
  plus the Rook `CephBucketTopic`/`CephBucketNotification` CRDs (Rook >= 1.17
  suffices only when no `mechanism` override is used; >= 1.18 is required for
  `userSecretRef`/`passwordSecretRef`).
- Knative Eventing core **and** the Knative Eventing Kafka
  `KafkaSource` CRD/controller (`scripts/dev/install-knative-kafka.sh` installs
  them locally). Bucket notifications render one `KafkaSource` per enabled
  event that sinks directly to the app; remove any manual `KafkaSource`/Broker
  `Trigger` for the same topic.
{% if kafka_cluster_auth_type == "scram" or kafka_cluster_tls_enabled %}
- The managed Kafka cluster is configured with
  {% if kafka_cluster_auth_type == "scram" %}SCRAM authentication{% endif %}{% if kafka_cluster_auth_type == "scram" and kafka_cluster_tls_enabled %} and {% endif %}{% if kafka_cluster_tls_enabled %}TLS{% endif %}
  for bucket notifications. This authenticated/TLS path is Experimental.
  {% if kafka_cluster_auth_type == "scram" and kafka_managed_provider != "strimzi" %}
  Create the Redpanda superuser Secret named
  `{{ kafka_redpanda_sasl_secret_ref }}` in `users.txt` format.
  {% endif %}
  {% if kafka_cluster_tls_enabled %}
  Rook has no Kafka CA reference, so notification `disableVerifySSL` defaults
  to `true`; set it to `false` only when RGW trusts the Kafka CA.
  {% endif %}
  {% if kafka_cluster_auth_type == "scram" or kafka_cluster_tls_enabled %}
  Create the Knative Kafka Broker auth Secret named
  `{{ kafka_broker_auth_secret_name }}` in `{{ target_namespace }}`.
  {% endif %}
  With `useSSL: false`, Rook requires
  `rgw_allow_notification_secrets_in_cleartext=true` on RGW.
{% endif %}
- `kafka.cluster.topics.create` is {{ kafka_cluster_topics_create }}; when set
  to false the notification topics and ACLs must already exist (or provider
  auto-create must be allowed).
{% endif %}
{% endif %}
{% if feature_cron and workload_type == "Knative" %}
- Knative Eventing (the `PingSource` CRD and `pingsource-mt-adapter`).
{% endif %}
{% if feature_keda and event_source_kafka and workload_type == "Knative" %}
- KEDA is installed cluster-wide by the generated `keda` Flux Kustomization
  (`deploy/flux/keda-kustomization.yaml`), which also enables Knative's
  `controller-autoscaler-keda` feature flag in `config-kafka-features`.
  Keep `min-scale = "{{ keda_min_scale }}"` (the default 1 avoids cold-start
  consumer-group rebalancing); see `docs/KEDA_AUTOSCALING.md`.
{% endif %}
{% if feature_flagger and workload_type == "Knative" %}
- Prometheus reachable from the cluster at the configured canary gate URLs.
  Flux installs the Flagger operator and k6-loadtester (grafana/flagger-k6-webhook)
  from `deploy/flux/flagger-kustomization.yaml` as part of the enabled environment
  bootstrap.
{% endif %}
{% if feature_gha_runner %}
- The Actions Runner Controller installed cluster-wide and exposed as a Flux
  Kustomization named `actions-runner-controller` in `flux-system` (the
  generated runner Kustomization declares `dependsOn: actions-runner-controller`;
  if you installed the controller another way, create that Kustomization or
  remove the dependency), `github-auth-secret` in `actions-runner-system`, a
  StorageClass `{{ gha_runner_storage_class }}` for the runner work volume, and
  the PriorityClass `{{ gha_runner_priority_class }}`.
- **Bootstrap the runner before the first CI run, or CI jobs will queue.**
  Generated workflows use `runs-on: {{ project_name | replace: "_", "-" }}-runner`,
  but that scale set is only applied by `deploy/flux/config/<env>` during the
  Step 5 bootstrap. Before pushing for the first time, either apply the runner
  Kustomization directly:

  ```bash
  KUBECONFIG=/path/to/kubeconfig kubectl apply --server-side -f deploy/flux/git-repository.yaml
  KUBECONFIG=/path/to/kubeconfig kubectl apply -f deploy/flux/gha-runner-kustomization.yaml
  ```

  and wait for the runner scale set to register, or temporarily set `runs-on:
  ubuntu-latest` in the generated workflows that would run before Step 5 (at
  minimum `.github/workflows/ci.yaml` and `release.yaml`) for the first
  push/tag and restore them after Step 5.
{% endif %}
{% if git_auth_secret != "" %}
- Private repository: run
  `KUBECONFIG=/path/to/kubeconfig make git-auth` once per cluster to create the
  `flux-system` deploy-key Secret before bootstrapping.
{% endif %}
{% if image_pull_secret != "" %}
- A registry pull Secret named `{{ image_pull_secret }}` in the target
  namespace{% if env_dev or env_local %} (see
  `deploy/overlays/dev/image-pull-secret.sops.yaml.example`){% endif %}.
{% endif %}

## Which workflow builds which image

| Service | Image repository | Built by | Tags pushed |
|---|---|---|---|
| First service (`{{ project_name | replace: "_", "-" }}`) | `{{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}` | CI on push to `{{ default_branch }}` (`CI/CD Pipeline` -> `Build & Push`) and on `v*` tags (`Release` -> `Build Release Image ({{ project_name | replace: "_", "-" }})`) | CI: `latest`, `{{ default_branch }}`, `sha-<7>`, `ts-<timestamp>`; Release: `<version>` (`0.1.0`), `<major>.<minor>`, `<major>`, `release`, `sha-<7>`, `ts-<timestamp>` |
| Added service `<slug>` (`services/<slug>`) | `{{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}-<slug>` | Release only (`Release` -> `Discover Services` then `Build Release Image (<slug>)`) | Release: `<version>` (`0.1.0`), `<major>.<minor>`, `<major>`, `release`, `sha-<7>`, `ts-<timestamp>` |

Key details:

- `.github/workflows/ci.yaml` (`CI/CD Pipeline`) triggers on pushes to
  `{{ default_branch }}`, on pull requests targeting `{{ default_branch }}`, and
  only marks `latest` on `{{ default_branch }}`. Its `Build & Push` job is
  skipped for pull requests and builds **only the first service**. It never
  builds `services/<slug>` images.
- `.github/workflows/release.yaml` (`Release`) triggers only on `v*` tags. It
  discovers every workspace service with `scripts/list-services.sh` and builds
  one image per service in a matrix. Added-service images therefore do not exist
  until the first `v*` tag is pushed.
- The Release workflow pushes `release`, the version without the leading `v`
  (`v0.1.0` becomes `0.1.0`), `sha-<7>`, and `ts-<timestamp>`. It does **not**
  push `latest`. Only CI pushes `latest`, and only for the first service on
  `{{ default_branch }}`.
- CI publishes the first-service image under
  `{{ image_registry }}/{{ github_org }}/{{ project_name | replace: "_", "-" }}`
  (the workflow's `REGISTRY` and `IMAGE_NAME` env), matching the Release
  workflow, the HelmRelease, and the `ImageRepository` even when the GitHub
  repository is named `{{ github_repo }}`. If you change the organization or
  project slug after generation, update `IMAGE_NAME` in
  `.github/workflows/ci.yaml`, `GITHUB_ORG` in the Release discovery env, and
  the image repositories in the HelmRelease and `ImageRepository`.

{% if enable_image_updates %}
This project has `enable_image_updates=true`. Flux ships
`deploy/flux/image-repository.yaml`, `deploy/flux/image-policy.yaml`, and
`deploy/flux/image-update-automation.yaml`. The ImagePolicy selects the newest
`ts-<timestamp>` tag (fixed-width UTC timestamps sort chronologically with
`alphabetical: order: desc`; `sha-<7>` tags are kept for traceability, not
ordering), and `ImageUpdateAutomation` commits the selected tag back to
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
`sha-a1b2c3d`), matching `git rev-parse --short=7 HEAD`, and
`ts-<YYYYMMDDHHmmss>` for image automation.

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

Expect the same tags on each image: `0.1.0`, `0.1`, `0`, `release`, `sha-<7>`,
and `ts-<timestamp>`. Do not wait for `:latest` on an added-service image.

## Step 4: Make sure the HelmRelease tag exists

Before Flux reconciles:

- **First service:** `deploy/base/helmrelease.yaml` uses `tag: "latest"`, which
  CI pushed in Step 2. Optionally pin it to `release` or `0.1.0` for an immutable
  deployment (required if your cluster rejects `:latest`).
- **Added services:**
{% if enable_image_updates %}
  Flux reads the newest `ts-<timestamp>` tag published by Release through the
  service's `ImageRepository`/ImagePolicy, and `ImageUpdateAutomation` rewrites
  the HelmRelease marker to a matching tag. If you need pods running before that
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
  select the newest `ts-<timestamp>` tag.
{% endif %}

## Step 5: Bootstrap Flux

{% if env_staging or env_prod %}
Use `staging` or `prod` for a real cluster. The generated `dev` overlay points
{% if env_dev or env_local %}
at the local Kind registry (`kind-registry-dev:5000/...:dev`) and is meant for
{% endif %}
the local Kind workflow, not published registry images.
{% elsif env_dev or env_local %}
This project only has the `dev` deployment environment. Its overlay points at
{% if env_dev or env_local %}
the local Kind registry (`kind-registry-dev:5000/...:dev`), so patch its image
{% endif %}
repository/tag to a published registry image before reconciling it on a real
cluster.
{% else %}
This is a base-only project with no Flux environment Kustomizations; add one as
described in `docs/ENVIRONMENTS.md` before bootstrapping.
{% endif %}
{% if env_dev or env_local or env_staging or env_prod %}
```bash
# Private repositories only (when git_auth_secret was configured)
KUBECONFIG=/path/to/kubeconfig make git-auth

# First run: apply the GitRepository + Kustomizations (and operators)
KUBECONFIG=/path/to/kubeconfig make bootstrap {% if env_staging %}staging{% elsif env_prod %}prod{% else %}dev{% endif %}

# Later: commit, push, and re-apply the Flux bootstrap
KUBECONFIG=/path/to/kubeconfig make deploy {% if env_staging %}staging{% elsif env_prod %}prod{% else %}dev{% endif %}
```

`make bootstrap <env>` applies `deploy/flux/git-repository.yaml` and renders
`deploy/flux/config/<env>`; Flux then reconciles `deploy/overlays/<env>`.
Enabled deployment environments include the cluster-wide Flagger operator
(`flagger` Kustomization) when `feature_flagger` is enabled on a Knative
workload, the CloudNativePG operator when `feature_postgres` is enabled, and
the ARC runner scale set when `feature_gha_runner` is enabled (the ARC
controller itself is a cluster prerequisite).
{% endif %}

{% if env_dev or env_local or env_staging or env_prod %}
## Step 6: Verify the deployment

```bash
ENV={% if env_staging %}staging{% elsif env_prod %}prod{% else %}dev{% endif %}

# Flux source and reconciliation
kubectl -n flux-system get gitrepository {{ project_name | replace: "_", "-" }}
flux -n flux-system get kustomizations --watch
flux -n flux-system reconcile source git {{ project_name | replace: "_", "-" }}
flux -n flux-system reconcile kustomization {{ project_name | replace: "_", "-" }}-${ENV}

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
{% endif %}

## Common failure modes

- **Pods stuck in `CreateContainerConfigError`**: the
  `{{ project_name | replace: "_", "-" }}-secrets` Secret (or its `redis-url`
  key) is missing in `{{ target_namespace }}`, or the namespace itself does not
  exist yet. Create both as shown in Prerequisites.{% if env_local %} The `dev`
  overlay used by `make local-up` is the only environment that uses an
  in-cluster Redis literal instead of this Secret.{% endif %}
- **Added service stuck in `ImagePullBackOff` / `manifest unknown`**: its image
  is only built by the `Release` workflow on a `v*` tag, and Release never
  pushes `:latest`. Check the `Build Release Image (<slug>)` matrix job, then
  pin the service tag to `release`/`0.1.0` or enable image updates and let Flux
  pin the newest `ts-<timestamp>` tag.
- **First-service pull fails after a green CI run**: the GitHub repository path
  differs from the generation inputs (`github_org`/`project_name`), the image is
  private without `image_pull_secret`, the `Build & Push` job was skipped
  because the run was a pull request, or the branch pushed is not
  `{{ default_branch }}` (CI only triggers there).
- **`GitRepository` cannot clone**: private repository without `make git-auth` /
  the configured `git_auth_secret`, or `deploy/flux/git-repository.yaml` points
  at a different branch than `{{ default_branch }}`.
- **Flux Kustomization or HelmRelease not ready**: a cluster prerequisite is
  missing (Ceph RGW bucket provisioner and bucket StorageClass, PostgreSQL,
  Kafka, or runner StorageClasses, managed Kafka operator, Kafka broker for
  event ingestion or publishing, Knative Eventing/Kafka controller, Redis
  Secret, Prometheus for Flagger, ARC controller and runner PriorityClass,
  `sops-age` Secret, or the namespace's image pull Secret). Check
  `kubectl -n {{ target_namespace }} describe helmrelease <name>` and the
  source/kustomize controller logs in `flux-system`.
{% if feature_gha_runner %}
- **CI or Release jobs stay queued**: the `{{ project_name | replace: "_", "-" }}-runner`
  scale set does not exist yet (it is applied by the Flux bootstrap in Step 5),
  or the ARC controller/`github-auth-secret` is missing. Apply
  `deploy/flux/gha-runner-kustomization.yaml` first or use `ubuntu-latest`
  temporarily as described in Prerequisites.
{% endif %}
{% if feature_flagger and workload_type == "Knative" %}
- **Canary analysis fails / Flagger rolls back**: Prometheus is unreachable
  from `flagger-system` or does not scrape the Kourier gateway, or the
  `flagger` Kustomization/pods are not ready. See `docs/FLAGGER.md`.
{% endif %}
{% if enable_image_updates %}
- **Image automation did not update a tag**: no `ts-<timestamp>`, `release`, or
  `sha-<7>` tag was pushed yet (a PR run does not publish), `ImageRepository`
  cannot read the package, or branch protection blocks `ImageUpdateAutomation`'s
  push. The automation runs on a 5-minute interval and commits to
  `{{ default_branch }}`.
{% endif %}
{% if env_dev or env_local %}
- **`dev` overlay cannot pull images**: it is patched to
{% if env_dev or env_local %}
  `kind-registry-dev:5000/...:dev` for local Kind. Use a published-registry
{% endif %}
  environment or patch the overlay.
{% endif %}
