# Per-service deploy contract (interim)

> **Status:** interim contract for the `add-service` implementation
> (`scripts/add-service.sh` / `make add-service`). The user-facing guide is
> `docs/SERVICE_TEMPLATE.md`; this file fixes the deploy-side contract that both
> the first service and every added service must follow.

The template consumes the pinned `ksvc` chart (`ksvc` **2.7.0**, OCI
`oci://ghcr.io/enchantednatures/charts`) through `deploy/chart`. Do not edit the
chart repository and do not downgrade the pin.

## 1. Layout: one service, one self-contained deploy subtree

The first service stays at the repository root and keeps today's paths:

```text
deploy/
├── base/                       # first-service HelmRelease
├── overlays/{dev,staging,prod} # first-service per-env values/patches
├── components/                 # shared cluster-wide app infra (postgres, flagger)
├── chart/                      # local wrapper chart -> ksvc 2.7.0
├── dev/app-overlay/            # Kind-only adjustments
└── flux/                       # Flux Kustomizations + image automation
```

Every added service owns its **entire** deploy subtree under
`services/<service>/deploy/`:

```text
services/<service>/deploy/
├── base/
│   ├── kustomization.yaml
│   ├── helmrelease.yaml        # metadata.name: <service>
│   ├── database.yaml           # only when the shared CNPG cluster is reused
│   └── rbac.yaml               # only when enable_service_account is set
└── overlays/
    ├── dev/kustomization.yaml
    ├── staging/kustomization.yaml
    └── prod/kustomization.yaml
```

Nothing under `services/<service>/deploy/` may reference files outside its own
tree except the shared infrastructure it consumes read-only (the project-level
S3 claim Secret/ConfigMap, the CNPG cluster secret, OTel (and Redis when enabled)
endpoints). The service must **not** create another CNPG Cluster, operator,
broker, bucket claim, or `ImageUpdateAutomation`.

## 2. Registration: root overlays include the service subtree

`add-service` appends exactly one directory resource to each root environment
overlay (`deploy/overlays/{dev,staging,prod}/kustomization.yaml`):

```yaml
resources:
  - ../../base
  # Added services register their self-contained per-environment deploy
  # subtree here (written by `make add-service`):
  - ../../../services/<service>/deploy/overlays/<env>
```

Rules:

- The resource is a **directory** with its own `kustomization.yaml`. Directory
  resources across roots are allowed under kustomize's default load restrictor
  (`LoadRestrictionsRootOnly`); do **not** add `--load-restrictor=LoadRestrictionsNone`
  for this. That flag remains limited to raw-file references outside a
  kustomization root (today: the `make bootstrap` config render).
- The line is per environment; a service may be registered in one environment
  and not another only when the operator explicitly asks for that.
- Registration is idempotent: `add-service` must not append a duplicate line.
- The root overlays currently carry the line as a comment placeholder; the
  wrapper replaces it with a real resource line per service.

## 3. HelmRelease naming and values

Each service is one HelmRelease rendering the same local `deploy/chart` (ksvc
2.7.0). The release object and the rendered Knative/Deployment name are tied
together:

```yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: <service>
  namespace: <target_namespace>
spec:
  chart:
    spec:
      chart: ./deploy/chart      # path is resolved from the Flux GitRepository root
      sourceRef:
        kind: GitRepository
        name: <project>
        namespace: flux-system
      reconcileStrategy: Revision
  values:
    global:
      fullnameOverride: "<service>"
    services:
      app:
        nameOverride: ""          # empty -> the workload is named exactly fullnameOverride
```

Contract points:

- `metadata.name` is the service slug (`<service>`), **not** `<project>-<service>`.
  The first service's release keeps its existing name, `<project>`.
- `global.fullnameOverride` equals the service slug.
- `services.app.nameOverride` is `""`; one service per release (the `app` key is
  required because the chart's Kafka sink references a named services entry).
- Per-environment overlays patch only scale/resources/environment-specific
  values on that release (`target.name: <service>`); they do not rename it.
- Opt-in ServiceAccount/RBAC (`enable_service_account = true`) renders
  service-scoped `<service>-sa` resources in `base/rbac.yaml`. The HelmRelease
  sets the native `services.app.serviceAccountName` chart value (or the
  explicit `service_account` value when provided), which `ksvc` 2.7.0 renders as
  `spec.template.spec.serviceAccountName` on both Knative Service and Deployment
  pod templates without a post-renderer. Namespaced Role/RoleBinding is the default;
  `service_account_cluster_wide = true` is an explicit opt-in to
  ClusterRole/ClusterRoleBinding. Per-environment overlays patch explicit
  `metadata.namespace` values onto namespaced RBAC objects (ServiceAccount,
  Role, RoleBinding) and keep binding subjects in the environment namespace, so
  the RBAC stays namespaced even without a global Kustomize namespace
  transformer. Direct `cargo generate` callers must enforce the same
  least-privilege input validation as `scripts/add-service.sh` (no wildcard
  resources/verbs or malformed names). With the option off, no RBAC manifest,
  `serviceAccountName` value, or post-renderer patch is rendered.
- The first service's HelmRelease name, image, environment, and scaling must not
  change as part of this contract.

## 4. Shared infrastructure stays project-level

- PostgreSQL: one CNPG Cluster (`<project>-postgres`) owned by
  `deploy/components/postgres`. An added service that uses PostgreSQL adds a
  `Database` CR in its own subtree and points `APP__POSTGRES__DATABASE` at it;
  it never creates a second cluster or operator.
- S3: the project-level `<project>-app-data` Secret/ConfigMap (created by the
  chart's `objectBuckets` in the first-service release) is reused. Added
  services reference those names and must **not** declare `objectBuckets`.
- Redis (when enabled), telemetry, Kafka/Redpanda broker wiring, and the CNPG/Flagger/ARC
  operators are read from the existing project manifests; there are no
  per-service copies.

## 5. Kind app-overlay: keep the `objectBuckets` removal name-targeted

{% if env_local %}
`deploy/dev/app-overlay/kustomization.yaml` removes
{% endif %}
`/spec/values/objectBuckets` because Kind has no bucket provisioner. The JSON6902
patch **must keep its `name` target** pointing at the first-service HelmRelease:

```yaml
patches:
  - target:
      kind: HelmRelease
      name: <project>
    patch: |-
      - op: remove
        path: /spec/values/objectBuckets
```

A generic kind-only target will match added-service HelmReleases that have no
`objectBuckets` key; kustomize then fails the entire render with
`Unable to remove nonexistent key: objectBuckets`. Added services intentionally
never declare `objectBuckets`, so the name target is part of the contract.

## 6. Image updates

`deploy/flux/image-update-automation.yaml` scans the repository root:

```yaml
  update:
    path: ./
    strategy: Setters
```

Why: the first service's setter marker lives in `deploy/base/helmrelease.yaml`,
while added services keep their markers under `services/<service>/deploy/`. A
narrower path (`./deploy`) would silently skip added services.

Marker contract (in each service HelmRelease):

```yaml
        image:
          repository: "<registry>/<org>/<service>"
          tag: "latest"  # {"$imagepolicy": "flux-system:<service>:tag"}
```

- First service marker/policy/image repository use the **platform project
  slug**, `<project>` (e.g. `ghcr.io/acme/orders`).
- Added services use `<project>-<service>` (e.g.
  `ghcr.io/acme/orders-worker`).
- The shared `ImageUpdateAutomation` is the only automation object; do not
  render a per-service one. Added services add only their `ImageRepository`
  and `ImagePolicy` objects (`<project>-<service>`), referenced from
  `deploy/flux/config/<env>/kustomization.yaml` when image updates are enabled.
- `deploy/flux/image-repository.yaml` must use the platform project slug
  (`{{ image_registry }}/{{ github_org }}/<project>`), **not** the Git
  repository name (`github_repo`). The release workflow builds the project
  image, so image automation must watch that image; using `github_repo` makes
  Flux track an image that may never exist when the repository name differs
  from the project slug.

## 7. Chart 2.7.0 constraints that shape the contract

- `workload.type: Knative` renders a Knative Service; `workload.type: Deployment`
  renders `apps/v1 Deployment` + core `v1 Service` + optional
  `PodDisruptionBudget` and emits no `autoscaling.knative.dev` annotations or
  HPA. Single-replica environments disable the PDB; `workload_strategy_type:
  Recreate` renders natively via `workload.strategy.type: Recreate`, and is
  Deployment-only (the chart rejects Knative + Recreate and Recreate combined
  with non-default `maxUnavailable`/`maxSurge` values).
- `services.<key>.serviceAccountName` is a native `ksvc` 2.7.0 value supported
  for both workload types. The chart validates it as a Kubernetes DNS-1123
  subdomain, renders `spec.template.spec.serviceAccountName` on the workload pod
  template when non-empty, and leaves the field unset for empty/unset values
  (the default ServiceAccount). It does not create ServiceAccount/RBAC objects.
  An invalid or non-string value fails the chart render.
- `flagger.enabled` is Knative-only; the chart fails closed for a Deployment.
  Added-service canaries use the chart's `metrics.successRateThreshold` and
  `metrics.latencyP99ThresholdMs` fields (never the removed
  `metrics.prometheusAddress` field), keep `loadTest.enabled: false`, and inherit
  the threshold values from the platform HelmRelease when present. The builtin
  gates query the cluster-wide Flagger operator `metricsServer`; with load
  testing disabled, added services rely on organic gateway traffic during
  rollout (the platform owns the k6-loadtester and per-environment custom-metric
  `MetricTemplate`).
- `kafka.sources.*.sink` must reference a Knative service; the chart fails
  closed for a Deployment sink.
- Kafka source and publish paths are independent: `kafka_source_topic` keys
  `kafka.sources` / the `KafkaSource` and `kafka_publish_topic` feeds the
  publisher configuration; both fall back to `kafka_topic`. The root managed
  cluster emits `kafka.topics` for the publish topic (ksvc >= 2.3.0), while an
  added service reuses the project broker through `kafka.sources` and does not
  provision its own cluster. Distinct topics keep a service from consuming its
  own published events.
- The template uses the `pingsources` addition when `feature_cron` is enabled.

## 8. Verification for a composed project

From a generated project (or a fixture with an added service):

```bash
# Directory resources across roots work under the default restrictor.
{% if env_dev or env_local %}
kubectl kustomize deploy/overlays/dev
{% endif %}
{% if env_staging %}
kubectl kustomize deploy/overlays/staging
{% endif %}
{% if env_prod %}
kubectl kustomize deploy/overlays/prod
{% endif %}

# First-service chart resolves the pin. Run this in the generated project:
# in the template source, deploy/chart/Chart.yaml is still Liquid and cannot
# be parsed by Helm before generation.
helm dependency build deploy/chart          # resolves ksvc 2.7.0 (minimum for KafkaSource annotations)

# Kind overlay keeps working with a service that has no objectBuckets.
{% if env_local %}
kubectl kustomize deploy/dev/app-overlay
{% endif %}
```

The first service's dev/staging/prod renders are validated by the template CI
against the pinned chart; loader whitespace for unused blocks does not change
functional fields.

## 9. Resource-name collision safety

Because each service's chart resources are named from its slug
(`global.fullnameOverride`), generated names are service-scoped. `add-service`
must still guard against collisions with existing manifests before generating,
since Flux/Kustomize pruning can delete or overwrite a colliding resource:

- Resolve the planned resource names from the effective options, applying the
  pinned chart's 63-character truncation: `<slug>` (and chart-rendered
  resources), the effective Kafka publish/source topics and
  KafkaSource/DLQ/Trigger names when Kafka is enabled, and `<project>-<slug>` /
  `<project>-<slug>-release` Flux image
  resources when image updates are enabled.
- Scan existing manifests under `deploy/` and `services/*/deploy/` (excluding
  Helm chart sources/templates, `*.example` files, and `*.sops.yaml` encrypted
  manifests that cannot be parsed without the key) plus a non-empty
  `services/<slug>/` directory. App resources are compared within the target
  app namespaces (and namespace-less base manifests, which overlays may
  transform into a target namespace); Flux image resources are compared within
  `flux-system`. Matching is intentionally conservative across kinds within
  those namespaces (any manifest with a planned name counts as a collision, so
  use `--force` for a deliberate reuse). Unparseable manifests are skipped with
  a warning, never silently.
- On a collision, refuse before generating or writing (including in `--dry-run`)
  and print the conflicting file, kind, and name, explaining the pruning risk
  and suggesting a different slug.
- With `--force`, warn about the colliding resources and the pruning risk and
  continue deliberately (also allowing an explicit overwrite of a non-empty
  service directory).
