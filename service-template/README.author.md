# Service sub-template (author guide)

This directory is the **thin-service** cargo-generate template that ships inside the
platform template. It is not a template a user generates directly at the repository
root: it is selected positionally as the second argument to `cargo generate`.

> This file is author-facing documentation for the template itself. It is listed in
> `[template] ignore`, so it never appears in a generated service. Generated services
> get their own README from `README.md.liquid` (Todo 13).

## Invocation

The supported invocation (proved in `.omo/evidence/task-1-service-template.md`) is:

```bash
cargo generate --git <template-repo> service-template \
  --name <service-slug> \
  --init \
  --values-file <values.toml> \
  --destination <workspace>/services/<service-slug>
```

Notes:

- `<workspace>/services/<service-slug>` **must already exist** (`mkdir -p` first).
- `--init` writes directly into the destination and does not create a nested `.git`.
- The values file must be a TOML file with a `[values]` table; the CLI flag is
  `--values-file` (see [`docs/GENERATION.md`](../docs/GENERATION.md)).
- Every placeholder must be present in the values file for non-interactive runs;
  defaults only apply in `--silent` mode. `scripts/add-service.sh` supplies all of them.
- Never invoke `cargo generate` at the template root without the positional
  `service-template` argument: the root is itself a template and would be expanded
  instead of this sub-template.
- Do **not** add `[template] sub_templates` here. In cargo-generate 0.23.x it injects
  an interactive chooser and fails non-interactive generation with
  `Error: IO error: not a terminal`.

## Placeholder contract

The `scripts/add-service.sh` wrapper (Todo 15/17) is the intended caller and computes
these values from the generated project's local manifests:

| Group | Placeholders |
| --- | --- |
| Identity | `service_slug`, `generation_profile`, `db_name`, `project_slug`, `image_registry`, `github_org` |
| Features | `include_redis`, `include_postgres`, `include_s3`, `kafka_publish`, `kafka_source`, `workload_deployment`, `workload_strategy_type`, `workload_pdb_enabled`, `enable_flagger`, `enable_image_updates` |
| ServiceAccount/RBAC | `enable_service_account`, `service_account_cluster_wide`, `service_account_api_group`, `service_account_resources`, `service_account_verbs` |
| Workload options | `replicas`, `pdb_enabled`, `service_account` |
| Environments | `target_namespace_dev`, `target_namespace_staging`, `target_namespace_prod` |
| Reused infrastructure | `pg_cluster`, `pg_app_secret`, `pg_ca_secret`, `pg_pooler_host`, `redis_url`, `otel_endpoint` (Redis fields are used only when `include_redis = true`) |
| Kafka | `kafka_bootstrap_servers`, `kafka_bootstrap_servers_staging`, `kafka_bootstrap_servers_prod`, `kafka_topic`, `kafka_consumer_group`, `kafka_source_topic`, `kafka_publish_topic` |
| Canary gates | `canary_success_rate_threshold`, `canary_latency_threshold_ms` (inherited from the platform HelmRelease when present) |

`service_slug` is the kebab-case identity used for every Kubernetes/resource/image
name; cargo-generate derives the snake-case `crate_name` from `--name` for the Rust
package. `db_name` must be a PostgreSQL-safe identifier (<= 63 bytes) and must not be
`app`, `postgres`, `template0`, or `template1`.

## Workload and feature gating

- `workload_deployment = false` (default) renders a Knative Service; `true` renders a
  plain Kubernetes Deployment.
- `workload_strategy_type` selects `RollingUpdate` (default) or `Recreate` for a
  Deployment; `ksvc` 2.3.0 renders `workload.strategy.type: Recreate` natively
  (Deployment-only, with no HelmRelease post-renderer). `scripts/add-service.sh`
  exposes it as `--workload-strategy` (or
  `make add-service NAME=<slug> WORKLOAD_STRATEGY=Recreate`).
- `workload_pdb_enabled` (default `true`) renders the PodDisruptionBudget for
  multi-replica environments; the single-replica dev overlay disables it.
  `scripts/add-service.sh` exposes it as `--disable-pdb`/`--enable-pdb` (or
  `make add-service NAME=<slug> WORKLOAD=deployment PDB=0|1`).
- `kafka_source` is **Knative only**. The wrapper rejects it for Deployment mode; the
  conditional ignore block prunes the Knative KafkaSource files when it is false or
  when `workload_deployment = true`.
- `enable_flagger` is **Knative only**. `[conditional.'!enable_flagger || workload_deployment']`
  prunes the canary file, so a Deployment render cannot contain a Canary even if the
  value is supplied. Added-service canaries set the chart's `metrics.successRateThreshold`
  and `metrics.latencyP99ThresholdMs`, keep `loadTest.enabled: false`, and never emit the
  removed `metrics.prometheusAddress` field; builtin gates query the platform Flagger
  operator's cluster-wide `metricsServer`. Because load testing is disabled, the
  added service needs organic traffic through the Knative gateway during rollout
  (enable `loadTest` manually only after replacing the chart's default
  `<service>-canary` script target with the service FQDN).
- `include_redis` reuses the project-level Redis Secret (`APP__REDIS__URL`);
  when false the service omits `[redis]`, the env entry, and the service-core
  `redis` feature so it starts without Redis. `scripts/add-service.sh` detects
  whether the platform project was generated with `feature_redis`.
- `include_postgres` reuses the existing CNPG cluster: the service gets a `Database`
  CR and its own database name, but never a Cluster/Pooler/ObjectStore/backup stack.
- `include_s3` reuses the project-level `<project_slug>-app-data` Secret/ConfigMap.
  Added services never declare `objectBuckets`.
- `enable_image_updates` adds per-service Flux image resources; the shared
  `ImageUpdateAutomation` in `deploy/flux/` remains the only automation.
- `enable_service_account` generates `deploy/base/rbac.yaml` with a
  service-scoped `ServiceAccount` named `<service>-sa` and a minimal RBAC rule
  for `service_account_resources` / `service_account_verbs` in
  `service_account_api_group`. The default is a namespaced `Role`/`RoleBinding`;
  `service_account_cluster_wide = true` explicitly opts into a
  `ClusterRole`/`ClusterRoleBinding`. The HelmRelease sets the native
  `services.app.serviceAccountName` value to `<service>-sa`, which `ksvc` 2.3.0
  renders on both Knative Service and Deployment pod templates. When the option
  is off, `rbac.yaml` is pruned and the HelmRelease value is omitted. Direct
  `cargo generate` callers bypass `scripts/add-service.sh` validation, so they
  must enforce the same least-privilege rules (non-empty comma-separated
  lowercase resources/verbs, no `*`, empty or valid lowercase API group, and a
  slug <= 60 characters) before rendering.
- `generation_profile = "minimal"` prunes `src/handlers/api.rs` and omits the
  OpenAPI/Swagger route and demo `/hello` handler (the minimal workspace has no
  `utoipa`). The wrapper inherits the profile from the platform snapshot.
- `replicas` (Deployment mode) empty keeps per-env defaults (dev 1, staging 2,
  prod 3); a positive integer overrides all environments. `pdb_enabled` toggles
  the PodDisruptionBudget; `replicas = "1"` automatically disables it because a
  single replica cannot satisfy `minAvailable: 1`. `service_account` renders a
  `ServiceAccount` manifest and sets `services.app.serviceAccountName` in the
  HelmRelease values (an explicit `service_account` takes precedence over
  `enable_service_account` when both are present).
- `kafka_source_topic` selects the topic consumed by a Knative `KafkaSource`
  and `kafka_publish_topic` selects the publisher topic; both are independent and
  empty falls back to the shared `kafka_topic` (which `scripts/add-service.sh`
  defaults to `<slug>-events`). Separate source and publish topics prevent the
  service from consuming its own published events. The sanitised source topic
  keys `kafka.sources`; the DLQ Service name `<service>-<key>-dlq` is truncated
  to 63 characters (trailing dash trimmed) to match the chart's
  `ksvc.kafkaDlqName`.

## Deploy file layout

```text
deploy/
├── base/
│   ├── kustomization.yaml          # HelmRelease + optional Database/RBAC/ServiceAccount
│   ├── helmrelease.yaml            # workload kind, env, PG CA, Kafka, flagger, SA
│   ├── database.yaml.liquid        # include_postgres only
│   ├── rbac.yaml.liquid            # enable_service_account only
│   └── serviceaccount.yaml.liquid  # service_account only
├── overlays/{dev,staging,prod}/
│   └── kustomization.yaml          # explicit namespace + per-env patches
└── flux/                           # enable_image_updates only
    ├── kustomization.yaml
    ├── flux-image-repository.yaml
    └── flux-image-policy.yaml
```

The `flux/` directory is deliberately **not** referenced from `base/` or the app
overlays: app overlays do not use a global `namespace` transformer (every
app-scoped resource declares its namespace explicitly, and cross-namespace
resources such as `flux-system` RBAC keep their own namespace). The platform's
`deploy/flux/config/<env>/kustomization.yaml` registers this directory when
image updates are enabled. No per-service `ImageUpdateAutomation` is rendered.

## Limitations of the pinned chart (ksvc 2.4.0)

- No HPA for Deployment workloads.
- No Flagger/Deployment canary support (canaries are Knative-only).
- KafkaSource sinks are Knative-only; Deployment services may publish to Kafka but
  cannot consume through a KafkaSource.
- Deployment exposure follows the chart's `service.type` (ClusterIP by default;
  LoadBalancer/NodePort supported by the chart). No Knative URL/ingress is synthesized.
- `services.app.serviceAccountName` is rendered natively by `ksvc` 2.3.0 for
  both workload types; unset means the default ServiceAccount, and the chart
  does not create ServiceAccount/RBAC resources.

## Hooks

This template intentionally has **no** post-generation hooks. The wrapper runs
`cargo fmt` after rendering. This avoids `--allow-commands` approval prompts and
sandbox surprises during service generation.
