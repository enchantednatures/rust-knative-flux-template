# Adding a service to a generated project

Generated projects are Cargo workspaces: the first service is the workspace root
package and every later service lives at `services/<service-slug>/`. A later service
can be a scale-to-zero Knative Service or a plain Kubernetes Deployment.

The normal path is:

```bash
make add-service NAME=orders-api WORKLOAD=knative
```

`make add-service` is backed by `scripts/add-service.sh`. It detects the
existing project's PostgreSQL cluster, S3 bucket claim, telemetry endpoint, optional Redis when enabled,
Kafka broker, namespaces, and image-update settings from local manifests, computes
the template values, runs the service template, and registers the new service in the
per-environment overlays. Environments disabled in the project snapshot
(`env_local`, `env_dev`, `env_staging`, `env_prod`) are omitted from the added
service's deploy subtree and snapshot, and `add-service` does not register the
service in overlays that were not generated (local implies dev).

Deployment-specific options are also exposed through the wrapper (and recorded
in the service snapshot):

```bash
# Singleton Deployment with Recreate rollouts and no PDB
make add-service NAME=orders-api WORKLOAD=deployment \
  WORKLOAD_STRATEGY=Recreate PDB=0

# Equivalent direct wrapper invocation
./scripts/add-service.sh --name orders-api --workload deployment \
  --workload-strategy Recreate --disable-pdb
```

`make` passes the options as variables (`WORKLOAD_STRATEGY=RollingUpdate|Recreate`
and `PDB=1|0`; `PDB=0` passes `--disable-pdb`). The script also accepts
`--workload-strategy Recreate` and `--disable-pdb` directly. `--enable-pdb`/`--pdb`
restores the default; `--no-pdb` is an alias for `--disable-pdb`. Both options
are ignored for Knative services.


### Script options

Pass flags directly through `make add-service ... ARGS='...'`, or use the
wrapper variables in the last column:

| Flag | Wrapper variable | Effect |
| --- | --- | --- |
| `--kafka-topic <name>` | `KAFKA_TOPIC` | Shared Kafka topic fallback (default `<slug>-events`) |
| `--kafka-publish-topic <name>` | `KAFKA_PUBLISH_TOPIC` | Topic used by the event publisher (default `--kafka-topic`) |
| `--kafka-consumer-group <name>` | `CONSUMER_GROUP` (or `KAFKA_CONSUMER_GROUP`) | KafkaSource consumer group (default `<slug>-consumers`) |
| `--kafka-source-topic <name>` | `KAFKA_SOURCE_TOPIC` | Topic consumed by the Knative KafkaSource (default `--kafka-topic`) |
| `--replicas <n>` | `REPLICAS` | Deployment replicas override for every environment (default per-env 1/2/3) |
| `--disable-pdb` | `DISABLE_PDB=1` | Omit the Deployment PodDisruptionBudget |
| `--service-account <name>` | `SERVICE_ACCOUNT` | Render a ServiceAccount and bind the workload pod template to it |

`--replicas` and `--disable-pdb` are Deployment-only; the wrapper warns and
ignores them for Knative workloads. `--replicas 1` automatically disables the
PodDisruptionBudget (a single replica cannot satisfy `minAvailable: 1`), with a
warning, unless `--disable-pdb` was already passed. `--kafka-topic`,
`--kafka-publish-topic`, `--kafka-consumer-group`, and `--kafka-source-topic`
let added services target existing topics and a consumer group without editing
the generated manifests. `--kafka-topic` is the shared fallback;
`--kafka-publish-topic` and `--kafka-source-topic` control the publisher and
KafkaSource paths independently, so publications do not loop back into the
service's own consumer when the topics differ. The dry-run next-step guidance
checks each effective topic (deduped) using the sanitized `kafka.sources` key.
`--service-account` renders
`deploy/base/serviceaccount.yaml` and sets `services.app.serviceAccountName`
in the HelmRelease values, which the chart renders on the Knative Service or
Deployment pod template. A Knative source's generated DLQ name is truncated to
the chart's 63-character limit so the DLQ post-renderer patch still targets the
right Service.

Example:

```bash
make add-service NAME=orders-api WORKLOAD=deployment REPLICAS=3 DISABLE_PDB=1 \
  SERVICE_ACCOUNT=orders-runner KAFKA_PUBLISH=1 KAFKA_TOPIC=orders-events
make add-service NAME=orders-api KAFKA_PUBLISH=1 KAFKA_SOURCE=1 \
  KAFKA_PUBLISH_TOPIC=orders-events KAFKA_SOURCE_TOPIC=approval-requests
make add-service NAME=tofu-approvals KAFKA_SOURCE=1 \
  ARGS='--kafka-source-topic tofu-events --kafka-consumer-group approvals-consumers'
```

For Timely Dataflow stream-processing services (Kafka ingestion, dedicated
Timely worker threads, optional DataFusion/Iceberg/OpenDAL lakehouse), use the
companion generator `make add-dataflow-service NAME=<slug>` /
`scripts/add-dataflow-service.sh`. It shares detection, registration, and
snapshot logic with `add-service.sh` and renders `dataflow-template/`; see
[DATAFLOW_SERVICE.md](DATAFLOW_SERVICE.md).

`scripts/add-service.sh` runs the cargo-generate preflight before rendering. If
the CLI is missing or older than 0.23.14, install the pinned 0.25.1 CLI with
`make bootstrap-cargo-generate` and re-run. The direct invocations below require
the same CLI version.

## Direct cargo-generate invocation

The service template is the `service-template/` subfolder of the platform template.
cargo-generate selects it **positionally**, as the second argument:

```bash
mkdir -p services/orders-api

cargo generate --git <template-repo> service-template \
  --name orders-api \
  --init \
  --values-file /tmp/orders-api-values.toml \
  --destination services/orders-api
```

The same form works with a local checkout:

```bash
cargo generate --path <template-root> service-template \
  --name orders-api \
  --init \
  --values-file /tmp/orders-api-values.toml \
  --destination services/orders-api
```

Requirements proven during the template probes:

- The destination directory must already exist; create it with `mkdir -p` first.
- `--init` writes the service directly into the destination (no nested `.git`).
- `--values-file` must point to TOML with a `[values]` table. See
  [docs/GENERATION.md](GENERATION.md) for the pinned CLI version, flag, and
  format.
- Supply every placeholder in the values file for non-interactive runs; defaults are
  used only in `--silent` mode.
- Do not run `cargo generate` at the template root without `service-template`: the
  root is itself a template and would be expanded instead.
- The template does not use `sub_templates`; that option forces an interactive
  chooser and breaks CI generation.

The template origin used by `scripts/add-service.sh` is rendered into the generated
project at `scripts/service-template.env` (`TEMPLATE_REPO_URL` and `TEMPLATE_REF`).
Forks should override the `template_repo_url` and `template_ref` values at generation
time. `TEMPLATE_GIT_URL` / `SERVICE_TEMPLATE_REF` remain supported environment
overrides in the wrapper.

## Template values

| Group | Placeholders |
| --- | --- |
| Identity | `service_slug`, `generation_profile`, `db_name`, `project_slug`, `image_registry`, `github_org` |
| Features | `include_redis`, `include_postgres`, `include_s3`, `kafka_publish`, `kafka_source`, `workload_deployment`, `workload_strategy_type`, `workload_pdb_enabled`, `enable_flagger`, `enable_image_updates` |
| ServiceAccount/RBAC | `enable_service_account`, `service_account_cluster_wide`, `service_account_api_group`, `service_account_resources`, `service_account_verbs` |
| Workload options | `replicas`, `pdb_enabled`, `service_account` |
| Environments | `target_namespace_dev`, `target_namespace_staging`, `target_namespace_prod` |
| Reused infrastructure | `pg_cluster`, `pg_app_secret`, `pg_ca_secret`, `pg_pooler_host`, `otel_endpoint` (plus `redis_url` when `include_redis = true`) |
| Kafka | `kafka_bootstrap_servers`, `kafka_bootstrap_servers_staging`, `kafka_bootstrap_servers_prod`, `kafka_topic`, `kafka_consumer_group`, `kafka_source_topic`, `kafka_publish_topic` |
| Canary gates | `canary_success_rate_threshold`, `canary_latency_threshold_ms` (inherited from the platform HelmRelease when present) |

`service_slug` is kebab-case and is used for every Kubernetes, Flux, and image name.
cargo-generate derives the snake-case crate name from `--name`. `db_name` is a
separate PostgreSQL-safe identifier (<= 63 bytes) so a kebab service slug never
becomes an invalid database name. `generation_profile` is inherited by
`scripts/add-service.sh` from the platform project's
`.cargo-generate/values.toml` (`default` when the snapshot has no value).

## Minimal profile services

When the platform project was generated with `generation_profile = "minimal"`,
added services use the same profile: they omit OpenAPI/Swagger (`utoipa`,
`utoipa-swagger-ui`, `/swagger-ui`, `/api-docs/openapi.json`) and the demo
`/api/v1/hello` handler, matching the root service and the platform workspace's
dependency table (the minimal workspace has no `utoipa` entry). If you invoke
the service template directly on a minimal project, pass
`generation_profile = "minimal"` in the values file.

## Workload choice and feature support

| Option | Knative Service | Kubernetes Deployment |
| --- | --- | --- |
| `workload_deployment = false` / `true` | scale-to-zero Service | Deployment + Service (+ optional PDB values) |
| `workload_strategy_type` | ignored | `RollingUpdate` (default) or `Recreate` (single-replica rollouts) |
| `workload_pdb_enabled` | ignored | PDB for multi-replica envs; dev (1 replica) auto-disables it |
| `replicas` | not applicable (uses `scaling`) | overrides all environment replica counts |
| `pdb_enabled` | not rendered | toggles the PodDisruptionBudget (auto-off when `replicas` is `1`) |
| `service_account` | ServiceAccount + pod template binding | ServiceAccount + pod template binding |
| `kafka_publish` | supported | supported |
| `kafka_source` | supported (KafkaSource) | not supported (forced off) |
| `enable_flagger` | supported (builtin success-rate/p99 gates; `loadTest` disabled, relies on organic traffic) | not supported (forced off) |
| `include_postgres` | reuses the shared CNPG cluster via a `Database` CR | same |
| `include_s3` | reuses `<project>-app-data` Secret/ConfigMap | same |
| `enable_image_updates` | per-service Flux image resources | same |
| `enable_service_account` | service-scoped ServiceAccount + Role/RoleBinding (opt-in) | same |

Infrastructure is always reused, never re-provisioned: a new service does not create a
CNPG Cluster, Pooler, ObjectStore, backup schedule, operator, or object-bucket claim.
It gets its own database on the existing cluster and, when enabled, Kafka settings
default to its own topic (`<slug>-events`) and consumer group
(`<slug>-consumers`); override them to target an existing topic/group. S3 object
keys are namespaced by service name by convention.

Deployment services are exposed according to the chart's `service.type` (ClusterIP by
default; LoadBalancer/NodePort supported by the chart). They do not get a Knative URL
or ingress.

## Generated layout

```text
services/<service-slug>/
├── Cargo.toml                 # workspace member package
├── src/                       # thin service built on crates/service-core
├── config/                    # per-environment configuration
├── migrations/                # only when include_postgres
├── tests/
└── deploy/
    ├── base/                  # HelmRelease + optional Database/RBAC manifests
    └── overlays/{dev,staging,prod}/
```

### ServiceAccount and RBAC

Services that call the Kubernetes API can opt in with
`--enable-service-account` (or `ENABLE_SERVICE_ACCOUNT=1` with
`make add-service`). The generated `deploy/base/rbac.yaml` contains:

- a `ServiceAccount` named `<service>-sa`;
- a namespaced `Role` and `RoleBinding` named `<service>-sa` with one minimal
  rule (`configmaps` with `get,list,watch` by default);
- only when `--service-account-cluster-wide` is passed explicitly, a
  `ClusterRole` and `ClusterRoleBinding` instead of the namespaced pair.

All names are prefixed with the service slug so multiple services can share a
namespace. The HelmRelease sets the native `services.app.serviceAccountName`
value to the generated ServiceAccount (or to an explicit `service_account` when
both are provided), and `ksvc` 2.3.0 renders it as
`spec.template.spec.serviceAccountName` on the Knative Service or Deployment pod
template. Per-environment overlays keep binding subjects in the environment's
namespace.

Customize the rule with `--service-account-resources configmaps,pods`,
`--service-account-verbs get,list,watch`, and `--service-account-api-group apps`
(an empty value selects the core API group). With `make add-service` the
equivalent wrapper variables are `SERVICE_ACCOUNT_CLUSTER_WIDE`,
`SERVICE_ACCOUNT_API_GROUP`, `SERVICE_ACCOUNT_RESOURCES`, and
`SERVICE_ACCOUNT_VERBS`. The option and rule inputs are recorded in
`services/<service-slug>/.cargo-generate/values.toml`, so template updates
re-render the same RBAC. When the option is off (the default), no RBAC file,
`serviceAccountName` value, or post-renderer patch is generated.

Namespaced RBAC objects (`ServiceAccount`, `Role`, `RoleBinding`) get explicit
`metadata.namespace` patches in each per-environment overlay (and binding
subjects point at that environment's namespace), so the manifests keep their
namespace even in projects whose overlays do not use a global Kustomize
`namespace:` transformer.

**Direct cargo-generate invocation** bypasses the `add-service.sh` validation
and the Liquid template cannot reject values on its own. Before rendering with
`cargo generate --values-file`, enforce the same least-privilege
constraints: `service_account_api_group` must be empty or a lowercase Kubernetes
API group; `service_account_resources` and `service_account_verbs` must be
non-empty comma-separated lowercase names with no `*` wildcards; the slug must
be at most 60 characters so `<service>-sa` fits the 63-character DNS label
limit; and `service_account_cluster_wide = true` is only valid together with
`enable_service_account = true`.

The service keeps its complete deploy subtree next to its crate. The platform's root
overlays add the new service as a directory resource:

```yaml
resources:
  - ../../../services/<service-slug>/deploy/overlays/<env>
```

The deploy values contract (HelmRelease shape, env wiring, per-environment patches,
Kafka DLQ post-renderer, and optional ServiceAccount/RBAC wiring) is defined in
`docs/SERVICE_TEMPLATE_CONTRACT.md`.

## Resource-name Collisions and Pruning

`add-service` derives every Kubernetes and Flux resource name from the service
slug (through `global.fullnameOverride` and the service HelmRelease name), so a
unique slug keeps the generated resources isolated from existing services. The
root overlays are reconciled with Flux `prune: true`, however: if a newly
generated resource reuses the name of an existing resource, Flux/Kustomize can
replace it or prune the old object (for example another service's
ServiceAccount, RBAC, Database, or workload).

Before generating anything — including with `--dry-run` — `add-service` scans
the manifests under `deploy/` and every `services/*/deploy/` tree (excluding
Helm chart sources/templates, `*.example` files, and encrypted `*.sops.yaml`
manifests) and compares them with the names the planned service will use,
applying the pinned chart's 63-character name truncation:

- the service slug (`<slug>`) for its HelmRelease, Database, and chart-rendered
  workload/service resources;
- the Kafka topic (`<slug>-events`) and, for KafkaSource services, the
  truncated KafkaSource/DLQ/Trigger resources when Kafka is enabled;
- the Flux ImageRepository/ImagePolicy names (`<project>-<slug>`,
  `<project>-<slug>-release`) when image updates are enabled;
- an existing non-empty `services/<slug>/` directory (planned overwrite).

App resources are matched within the target app namespaces (plus namespace-less
base manifests that an overlay may assign to a target namespace); Flux image
resources are matched within `flux-system`. Same-name resources in unrelated
namespaces such as `observability` are ignored. Matching stays conservative
across kinds within those namespaces (any manifest with a planned name counts
as a collision, so use `--force` for deliberate reuse). Unparseable manifests
are skipped with a warning.

When a collision is found, the command prints the conflicting files, kinds, and
names and exits without writing. Pick a different `--name` to avoid the
collision, or re-run deliberately with `--force` (for example
`make add-service NAME=<slug> FORCE=1`) after reviewing the overlap; `--force`
warns that the existing resources may be pruned and also allows overwriting a
non-empty `services/<slug>/` directory.

## Updating a Service from the Service Template

`make add-service` records the values it used in
`services/<service-slug>/.cargo-generate/values.toml` (including the `--name` that
decides the service crate name and the template release as the merge base). That
lets the platform's update helper re-render and three-way merge the service
template later:

```bash
make template-update NAME=orders-api              # preview (nothing written)
make template-update NAME=orders-api APPLY=1      # merge into services/orders-api
```

Plain `make template-update` updates the root project and every service that has a
snapshot. See `docs/UPGRADING.md` for the merge semantics and limits.

## Limitations

- No HPA for Deployment workloads.
- No Deployment canaries; Flagger is Knative-only.
- KafkaSource consumption is Knative-only.
- The shared `ImageUpdateAutomation` owns image updates; per-service output only adds
  `ImageRepository`/`ImagePolicy` objects.
- Migrations retry with bounded backoff at startup because the CNPG `Database` CR may
  not be reconciled when the first pod starts.
