# Changelog

All notable changes to this template (and to the projects generated from it)
are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Separate Kafka source and publish topics (#265): `kafka_source_topic` controls
  the Knative `KafkaSource` consumer path and `kafka_publish_topic` controls the
  event publisher; both fall back to the existing `kafka_topic` value so
  existing generated projects and snapshots keep working. Prompts, config
  templates, overlays, and generated docs call out which value controls each
  path, and the service sub-template plus `scripts/add-service.sh`
  (`--kafka-publish-topic` / `KAFKA_PUBLISH_TOPIC`) support the split for added
  services. Managed Kafka projects now emit `kafka.topics` for the publisher
  through the pinned `ksvc` 2.3.0 chart (managed-user Write/Describe ACLs and
  topic CRs), while `kafka.sources` remains consumer-only. Distinct topics keep
  a service from consuming its own published events. Render tests cover both
  the legacy shared-topic fallback and a split-topic managed cluster, and the
  service render matrix covers split source/publish topics for added services.
- KEDA lag-based autoscaling for Knative `KafkaSource` consumers (#130):
  `feature_keda` installs the KEDA operator cluster-wide through Flux
  (`deploy/infrastructure/keda/` + `deploy/flux/keda-kustomization.yaml`),
  enables Knative's first-class `controller-autoscaler-keda` flag in the
  `config-kafka-features` ConfigMap, and renders `min-scale`, `max-scale`, and
  `lag-threshold` annotations onto the main `KafkaSource` from the new
  `keda_min_scale`, `keda_max_scale`, and `keda_lag_threshold` prompts.
  `scripts/dev/install-keda.sh`/`make dev-keda`, `make local-up`,
  `docs/KEDA_AUTOSCALING.md` (including the default `min-scale=1` rebalance
  caveat), a `keda-render` CI job, and a `with-keda` Kind E2E covering scale-up
  on lag and scale-down after idle are included. Local Kind now installs the
  Knative Eventing Kafka controller for `event_source_kafka` projects.
- KEDA operator HelmRelease pins chart `2.21.2` and declares explicit resource
  requests/limits for its operator, metrics server, and admission webhooks.

### Changed

- Adopted native `ksvc` 2.1.0 `services.<key>.serviceAccountName` rendering.
  Bumped the chart dependency and lock, removed the local wrapper-chart
  ServiceAccount shim (`deploy/chart/templates/common.yaml` now only invokes
  the ksvc loader), and pass `serviceAccountName` directly from generated
  HelmRelease values (including added-service ServiceAccounts/RBAC). Removed the
  service-template HelmRelease post-renderer patches and updated docs/tests to
  assert native value rendering and invalid-name rejection.
- Bumped the pinned `ksvc` chart from `2.0.0` to `2.6.0` (`Chart.yaml` and
  `Chart.lock`) to consume per-source `KafkaSource` metadata annotations
  natively, with matching doc/comment updates.

## [1.4.0] - 2026-12-23

### Added

- Environment selection: `env_local`, `env_dev`, `env_staging`, and `env_prod`
  generation toggles (default `true`) prune disabled overlays, Flux wiring,
  local Kind tooling, environment-only prompts, and dangling references.
  `env_local` implies dev; selecting no deploy environment yields a base-only
  project. `add-service.sh`, `service-template`, and `dataflow-template`
  inherit the selection in snapshots, and `scripts/test-environment-selection.sh`
  renders representative combinations. See `docs/ENVIRONMENTS.md`.
- Richer HTTP Prometheus metrics (#128): the shared metrics middleware now
  records `http_requests_total` and the `http_request_duration_seconds`
  histogram with a bounded `route` label taken from axum's `MatchedPath` route
  template (for example `/api/v1/items/{key}`), never the raw request path.
  Unmatched requests use the fixed `unmatched` route value. Added the
  `http_requests_in_flight` gauge by route (RAII-decremented on completion or
  cancellation), documented ready-to-paste per-route PromQL and explicit
  histogram buckets, and updated the service/dataflow templates to share the
  middleware. Streaming responses record timing/in-flight through response
  headers; open SSE connections remain tracked by `stream_connections_active`.
  The health test asserts the Prometheus exposition format, buckets, route
  templates, and that raw paths never leak into labels.
- Flagger canaries now use the ksvc chart's `services.app.flagger` block
  instead of a standalone `Canary` manifest, with generate-time prompts for
  `flagger.loadTester.{namespace,serviceName,scheme,port,path}` and
  `services.app.flagger.loadTest.{smokePath,path,smokeTimeout,timeout}` in
  addition to the existing success-rate/p99 thresholds. The custom metric gate
  is appended to the chart-rendered Canary by a HelmRelease postRenderer and
  backed by the per-environment-patched `custom-metric` MetricTemplate in
  `deploy/components/flagger`. The operator Kustomization installs Grafana's
  `flagger-k6-webhook` chart as `k6-loadtester` (Service port 80 -> 8000,
  `/launch-test`), so the chart-generated k6 webhooks work with the shipped
  operator stack. Because the chart's default k6 scripts target a
  `<service>-canary` host that the Knative provider never creates, the
  HelmRelease postRenderer also rewrites both webhook scripts to call the
  target Knative Service FQDN while keeping the configured paths and timeouts.
  `docs/FLAGGER.md`, the generated README, and CI render assertions cover the
  chart-rendered k6 webhook URLs, timeouts, and postrendered script targets. The thin
  service template now uses the chart's `metrics.successRateThreshold` /
  `latencyP99ThresholdMs` fields (with `loadTest` explicitly disabled) instead
  of the removed `metrics.prometheusAddress` field.
- Deployment workloads can now use a single-replica `Recreate` strategy
  (`workload_strategy_type = "Recreate"`), plus an explicit PDB toggle
  (`workload_pdb_enabled`). `ksvc` is bumped to 2.2.0 and renders
  `services.<key>.workload.strategy.type: Recreate` natively, so the HelmRelease
  Recreate postRenderer has been removed; Recreate on Knative or combined with
  non-default rolling fields fails chart validation. PDBs are
  automatically disabled in environments with `replicas = 1` and the wrapper
  chart rejects any enabled PDB whose `minAvailable` leaves zero voluntary
  disruptions (single-replica, numeric strings, and percentages rounded up to
  the replica count). The service sub-template supports the same strategy/PDB
  values, and `make add-service` exposes them through `--workload-strategy`
  and `--disable-pdb`/`--enable-pdb` (`WORKLOAD_STRATEGY` / `PDB` variables).
- Timely Dataflow service generator (#285): `scripts/add-dataflow-service.sh`
  and `make add-dataflow-service` render `dataflow-template/` through the shared
  `add-service.sh` detection, overlay registration, and values-snapshot logic.
  Generated services run Axum + a Timely worker group with bounded ingress,
  direct `rdkafka` (manual commit after processing) or Knative `KafkaSource`
  ingestion, `minScale >= 1` Knative defaults, and an optional `--lakehouse`
  path (DataFusion 54.2 + Iceberg REST/Gravitino 0.11 + OpenDAL 0.58.2) whose
  read-only `POST /query` endpoint is disabled unless explicitly enabled.
  See `docs/DATAFLOW_SERVICE.md`.

### Changed

- Removed unused Cargo manifest dependencies and features from generated
  projects, moved test/benchmark-only crates to `[dev-dependencies]`, and gated
  `chrono` behind `service-core`'s `kafka` feature. Added
  `scripts/check-manifest-warnings.sh`, which fails on Cargo unused-dependency
  warnings (default features and `--all-features`) and self-tests against a
  known-unused path dependency so an older toolchain cannot silently disable
  the gate. Generated CI and the template validation workflow run it.
- Generated projects, CI workflows, scripts, and docs now standardize on the
  `--values-file` flag with TOML `[values]` files for every non-interactive
  invocation. `docs/GENERATION.md` is the central reference and explains the
  legacy flag alias and the stale `--help` `key=value` wording;
  `scripts/check-template-values.sh` guards checked-in values files and rejects
  the legacy flag in active docs/workflows/scripts.
- `axum-cloudevents` is consumed from the public
  [`enchantednatures/axum-cloudevents`](https://github.com/enchantednatures/axum-cloudevents)
  git repository at tag `v0.1.2` instead of the private Kellnr registry. The
  generated project no longer gets `.cargo/config.toml`, CI no longer requires
  the `KELLNR_TOKEN` secret, and Docker builds no longer need the `cargo_token`
  BuildKit secret. The `kellnr_index` prompt, `scripts/bootstrap-ci-secrets.sh`,
  and the `make ci-secrets` targets were removed. Registry outages can no longer
  block CI or image builds. See `docs/CRATES.md`.
- Kustomize overlays no longer use a global `namespace:` transformer. Every
  app-scoped resource declares its namespace explicitly (`namespace:
  <target_namespace>` or a per-env service patch), so cross-namespace
  resources added to an overlay — for example RBAC intended for `flux-system` —
  keep the namespace written in their manifest instead of being moved into the
  app namespace. **Breaking for existing projects updated with `make
  template-update`:** the update removes `namespace:` from
  `deploy/overlays/{dev,staging,prod}/kustomization.yaml`, so any user-added
  namespaced resource that relied on that transformer must add an explicit
  `metadata.namespace`. Generated services already patch `HelmRelease` and
  `Database`; `scripts/add-service.sh` reads the target namespace from the base
  HelmRelease when the overlay has no `.namespace`. See "Explicit overlay
  namespaces" in `docs/UPGRADING.md`.

### Fixed

- Generation values presets are complete and validated against
  `cargo-generate.toml`. `ci/template-values-full.toml` now supplies the active
  Kafka, PostgreSQL/Barman, and template-origin values (`kafka_consumer_group`,
  `kafka_managed_provider`, `kafka_event_name`, `barman_plugin_installed`,
  `template_repo_url`, `template_ref`) and uses a real boolean for
  `postgres_pooler`; `template-values.toml` supplies the active template origin
  keys too. `scripts/check-template-values.sh` now resolves conditional
  placeholders for each preset, rejects unknown keys, wrong types, invalid
  choices/regexes, and inactive array values, and fails CI when a new active
  placeholder is missing from a preset. `--values <file>` validates one values
  file directly. `scripts/update-from-template.sh` reports missing no-default
  placeholders by name with the exact key to add instead of only dumping an
  opaque render failure. Template version is `1.4.0`.

- Service-template review follow-up: `add-service.sh` dry-run Kafka guidance now
  checks and prints every effective topic (deduped) using the sanitized
  `kafka.sources` key, so `--kafka-source-topic` and split publish/source topics
  report the right reuse state and `kafka-topics --create` command. The DLQ
  post-renderer target mirrors the chart's `ksvc.kafkaDlqName` 63-character
  truncation (trailing dash trimmed), so long source topics still strip the
  rejected `fieldRef` env. `--replicas 1` automatically disables the
  Deployment PodDisruptionBudget (and the template does the same), avoiding a
  single-replica `minAvailable: 1` PDB and rendering a warning; `pdb_enabled`
  reports the derived source in dry-run output. The render-matrix test applies
  HelmRelease `postRenderers` with kustomize over chart output and covers long
  DLQ names, ServiceAccount binding, single-replica PDB suppression, and the
  dry-run guidance. Template version advanced to `1.2.2`.
- Minimal profile review follow-up. `add-service` (and the `service-template`
  `generation_profile` placeholder) now inherit the platform project's profile
  so `make add-service` works on minimal projects: minimal services also omit
  OpenAPI/Swagger and the demo `/api/v1/hello` handler. CI adds a
  `minimal-deployment` matrix scenario covering Deployment plus feature-gated
  handlers, docs no longer reference a nonexistent `/api/v1/events` route, and
  the template version is bumped to `1.2.2`.- Bucket-notification review follow-up. The generation-input snapshot now
  records array placeholders, so `make template-update` keeps a multi-event
  `bucket_notification_events` list instead of reverting to `["put"]`; an array
  round-trip test covers it. `bucket_notifications_received_total` labels are
  bounded: only the known S3 operations map to `event_type`, and only canonical
  `/apis/.../kafkasources/<name>#<topic>` sources map to `topic` (otherwise
  `unknown`), so callers cannot grow the Prometheus label space. The
  bucket-notification test fails instead of skipping when `REQUIRE_REDIS` is set
  and asserts the metric labels. Redpanda `monitoring` is gated on
  `feature_grafana_dashboards` (its resources need the Prometheus Operator
  CRDs), and `enable_consumer_group_metrics` is a YAML list. Unknown notification
  events are skipped and per-event Liquid state is reset each iteration. Key
  prefix/suffix prompts reject quotes, backslashes, and newlines. Topic names are
  no longer truncated, so the KafkaSource/Trigger match the chart-created topic.
  CI renders the Strimzi chart (metricsConfig, Kafka Exporter, rendered
  `KafkaTopic` partitions) and exercises all six events with the default topic
  naming.
- ARC runner HelmRelease now leaves the chart-created
  `<name>-gha-rs-kube-mode` ServiceAccount/Role/RoleBinding intact (no
  `template.spec.serviceAccountName` override) and sets
  `securityContext.fsGroup: 1001` / `fsGroupChangePolicy: OnRootMismatch` on
  the PVC-backed work volume, so runner pods can create `_work/_tool`. The
  runner and dind images stay pinned for clusters running
  `disallow-latest-tag`. The template E2E asserts both the fsGroup and the
  absence of a serviceAccountName override.

### Added

- Tested generation presets for non-interactive project creation: `lean` maps
  to the root `template-values.toml` (default profile, no features), plus
  `presets/knative-kafka.toml` and `presets/deployment-kafka.toml`. Use
  `scripts/generate-from-preset.sh <preset> <project-name>` to map a preset name
  to `--values-file` and override `project_name`; direct
  `cargo generate --values-file template-values.toml` or
  `--values-file presets/<preset>.toml` works too. Preset names are restricted
  to plain lowercase identifiers (no path traversal), the wrapper runs through
  `scripts/generate-project.sh` and the central pinned `cargo-generate`
  preflight (`scripts/install-cargo-generate.sh` /
  `scripts/check-cargo-generate-version.sh`), and CI installs the pinned CLI.
  Presets are template-authoring inputs and do not ship to generated projects.
  Values files pre-declare `generation_profile = "default"` for compatibility
  with the minimal generation profile, and `lean` avoids colliding with
  that minimal profile's naming. `scripts/check-template-values.sh` validates
  all checked-in values files (`template-values*.toml`, `ci/template-values*.toml`,
  `presets/*.toml`) with a real condition parser, types/choices/regexes, and
  active conditionals, and adds `--values <file>`. `scripts/test-presets.sh`
  renders every preset silently, runs `cargo check --workspace`, asserts expected
  feature files, and proves Deployment suppression with a derived values file
  that enables Knative-only flags on Deployment. Documented in `CONTRIBUTING.md`
  and `docs/TEMPLATE_GUIDE.md`.
- Pinned `cargo-generate` tooling. `scripts/cargo-generate-version.sh` is the
  single source of truth for the exact tested version (0.25.1) and template
  minimum (0.23.14). `scripts/install-cargo-generate.sh` installs the exact
  checksum-verified release binary (or falls back to an exact `cargo install`),
  `scripts/check-cargo-generate-version.sh` fails fast with bootstrap guidance
  when the CLI is missing or too old, and generated projects gain
  `make bootstrap-cargo-generate` and `make check-cargo-generate`. The preflight
  runs before `make template-update`, `make add-service`, template generation
  (`scripts/generate-project.sh`), and every CI template render; all CI
  workflows install the same central pin instead of unpinned `cargo install`.
  `scripts/check-cargo-generate-pin.sh` guards the version against drift across
  configs, docs, and workflows, and `scripts/test-cargo-generate-tooling.sh`
  covers the preflight and bootstrap no-op paths.
- `add-service.sh` / `make add-service` workload and Kafka options:
  `--kafka-topic`, `--kafka-consumer-group`, `--kafka-source-topic`
  (using the topic independently for a Knative KafkaSource, with a sanitised
  source key and DLQ target), `--replicas` (Deployment replica override for all
  environments), `--disable-pdb`, and `--service-account` (renders a
  ServiceAccount and binds the workload pod template via a HelmRelease
  post-renderer patch). The values are recorded in the new service's
  `.cargo-generate/values.toml` snapshot so `make template-update` preserves
  them, and the render-matrix test covers the generated output.
- Opt-in ServiceAccount/RBAC generation for added services. `make add-service
  NAME=<slug> ENABLE_SERVICE_ACCOUNT=1` (or
  `scripts/add-service.sh --name <slug> --enable-service-account`) writes a
  service-scoped `<service>-sa` ServiceAccount plus a minimal namespaced
  Role/RoleBinding; `--service-account-cluster-wide` explicitly opts into
  ClusterRole/ClusterRoleBinding, and the API group/resources/verbs are
  configurable. The generated HelmRelease attaches the ServiceAccount to the
  chart-rendered Knative Service or Deployment via a post-renderer, and all
  choices are recorded in the service's `.cargo-generate/values.toml` snapshot.
  Per-environment overlays patch explicit namespaces on namespaced RBAC objects
  so they survive overlay shapes without a global namespace transformer, and
  direct `cargo generate` callers must enforce the documented least-privilege
  validation. Default output is unchanged when the option is off. See
  `docs/SERVICE_TEMPLATE.md`.
- Minimal generation profile (`generation_profile = "minimal"`, preset
  `template-values-minimal.toml`). Minimal projects omit Pact contract tests,
  Criterion benchmarks, property-based tests and demo validation helpers,
  OpenAPI/Swagger and the `utoipa` dependencies, and the demo `/api/v1/hello`
  handler while keeping health endpoints, metrics, tracing, graceful shutdown,
  configuration, CloudEvents handling, feature-gated endpoints, and deploy
  manifests. The default profile output is unchanged; CI renders the minimal
  profile and runs its generated tests. See `docs/UPGRADING.md`.
- Kyverno scaling guardrails (`feature_kyverno_guardrails`, default `false`).
  The app chart renders three `NamespacedValidatingPolicy` CRs for Knative
  autoscaling annotations, CNPG `instances`, and Dragonfly replicas/PDB. The
  HelmRelease sets `kyverno.enabled` / `kyverno.scaling.enabled`; new prompts
  pick the policy `apiVersion` (`policies.kyverno.io/v1` needs Kyverno >= 1.17,
  `v1beta1` works from 1.16) and the enforcement action (`Deny` or `Audit`).
  `scripts/dev/install-kyverno.sh` and `make dev-kyverno` install Kyverno into
  Kind, `make local-up` runs the install automatically, and the Kind E2E asserts
  an out-of-range Knative scale range is denied while a valid one is admitted.
  See `docs/KYVERNO_GUARDRAILS.md`.
- First-class `services.<key>.serviceAccountName` chart value. The local wrapper
  chart injects it into `spec.template.spec.serviceAccountName` for both Knative
  Service and Deployment workloads, validates the name, and leaves the rendered
  output unchanged when unset (default ServiceAccount behavior). The chart does
  not create ServiceAccount/RBAC resources; users can reference an existing or
  generated account without a HelmRelease post-renderer patch. Docs cover the
  Knative, Deployment, security, and per-service deploy contract. CI render
  tests assert both workload types, the unset default, and invalid/falsy
  rejection.

- `manage_namespace` generation option (default `true`). When `false`,
  `deploy/overlays/{dev,staging,prod}/namespace.yaml` is omitted and the
  generated overlays apply no Namespace resource or namespace-level metadata,
  so a cluster-managed namespace is never clobbered. App resources keep their explicit `namespace:
  {{ target_namespace }}` declarations.
  `manage_namespace = true` preserves the previous output.
- Generation-input snapshots. Every generated project records its answers in
  `.cargo-generate/values.toml` (hook-written, committed) and every service added
  with `make add-service` records its own in
  `services/<slug>/.cargo-generate/values.toml`. `make template-update`
  (`scripts/update-from-template.sh`) re-renders the template with those values
  at the recorded release (base) and the target ref (theirs) and three-way merges
  the result into the checkout: preview by default, `APPLY=1` to write,
  `NAME=<slug>` to scope to one service, `REF=<ref>` to pick a release,
  `ARGS='--base-ref …'` to override the base. Local edits, `add-service`
  overlay-registration lines, and conflicts are preserved or reported instead of
  being clobbered. Snapshots also record `[template] name` (the `--name` input
  that decides `crate_name`, which is independent of `project_name`) and the
  template version, so re-renders keep the crate name and advance the merge base.
  `scripts/check-template-values.sh` guards placeholder-list and version drift
  (root config, hook constant, service-template config) and
  `scripts/test-template-values.sh` covers generation, byte-identical round trip,
  service snapshots, and the merge/conflict/no-op paths.
- `feature_opencode_ci` prompt (default `false`). Generated projects get an
  OpenCode GitHub Actions workflow that runs on the ARC self-hosted runner (or
  `ubuntu-latest` when `feature_gha_runner` is off) with `review-pr`,
  `implement-feature`, `fix-issue`, automatic PR review, and `/oc` comment
  triggers. The templates live in `.opencode/commands/`, the read-only reviewer
  agent in `.opencode/agents/reviewer.md`, and
  `scripts/opencode-command.sh` expands `$ARGUMENTS` because `opencode run` does
  not expand slash commands. Review jobs use only `GITHUB_TOKEN`; write jobs
  use the `OPENCODE_GITHUB_TOKEN` fine-grained PAT and open draft PRs. The
  default model is `opencode-go/deepseek-v4.1-flash`, configurable with the
  `opencode_model` prompt, the `OPENCODE_MODEL` repository variable, or a
  per-run override. See `docs/OPENCODE_CI.md`.
- `feature_bucket_notifications` now supports a multi-select event list
  (`put`, `post`, `copy`, `multipart`, `delete`, `delete-marker`). Each selected
  event gets its own `CephBucketTopic`, `CephBucketNotification`, Kafka topic,
  KafkaSource, Trigger, and optional DLQ. Per-event key prefix/suffix filters,
  partition counts, and DLQ toggles are generated; a global topic prefix derives
  `<prefix>-<event>` topics. Topics remain chart-owned CRs and broker
  autocreation is disabled. Strimzi enables its JMX metrics ConfigMap and Kafka
  Exporter; Redpanda enables monitoring and consumer-group metrics for the
  stock provider dashboards. `bucket_notifications_received_total` now carries
  `event_type` and `topic`, and the app dashboard groups consumption by queue.
  Requires `cargo-generate >= 0.23.14`. The HelmRelease postRenderer applies
  per-event partitions to the chart-owned topic CRs until the chart exposes
  them natively.
- Endpoint tracing sub-spans. Every request now has an `http.request` root span
  (`TraceLayer` + `observability::make_http_span`) that extracts incoming
  W3C/B3 context, records `x-request-id`, `http.route`, and the response
  status, and excludes `/metrics`. Handler spans are children of the request
  span, and sqlx, OpenDAL, Redis, and Kafka operations are wrapped with
  `.instrument()` (`db.*`, `s3.*`, `redis.ping`, `kafka.publish`). Spawned
  Kafka publishes are instrumented before `tokio::spawn` instead of creating
  detached root traces. Also adds `telemetry.sampler`
  (`APP__TELEMETRY__SAMPLER`), `trace_id`/`span_id` fields in JSON logs,
  CloudEvent `traceparent` propagation plus a Kafka `traceparent` record
  header, Knative `config-tracing` wiring for local dev, and span-hierarchy
  regression tests.
- `feature_grafana_dashboards` prompt (default `false`). When enabled, the
  template renders `deploy/components/grafana-dashboards`: a ConfigMap labeled
  `grafana_dashboard: "1"` containing a service dashboard whose panels are
  feature-gated for Kafka, bucket notifications, scheduled work, and the
  Deployment/SSE workload. The dev stack gains
  `deploy/dev/observability/grafana.yaml` (Grafana 11 + `k8s-sidecar`), with
  `make dev-forward` exposing http://localhost:3000, and
  `docs/GRAFANA_DASHBOARDS.md` documents the sidecar, operator, and managed
  Grafana paths.
- HTTP metrics now carry a `status` label, and the app records
  `http_request_duration_seconds` as a true Prometheus histogram (explicit
  buckets in `service-core`) so `histogram_quantile` and the generated dashboard
  work. `scheduled_events_received_total` is recorded for cron ticks.
- `workload_type` prompt (`Knative` default, `Deployment` alternative) for
  long-lived services such as WebSockets and SSE. Deployment mode renders an
  `apps/v1 Deployment`, a core Service, and an optional PodDisruptionBudget
  with per-environment replicas, rolling-update controls,
  `terminationGracePeriodSeconds`, and `preStopSleepSeconds`. It also adds an
  optional standard `networking.k8s.io/v1 Ingress` with a pass-through
  annotations map, `ingressClassName`, host/path, and TLS values. Knative-only
  features (Flagger, KafkaSource/Trigger, PingSource, DomainMapping) are
  suppressed in Deployment mode. A new `GET /api/v1/stream` SSE example,
  `docs/LONG_RUNNING_WORKLOADS.md`, render assertions, and a Kind E2E that keeps
  the connection open past Knative's 300s timeout cover the new mode.
- `kafka_managed_provider` prompt (under `kafka_managed_cluster`, default
  `redpanda`; set `strimzi` for a Strimzi operator). The generated HelmRelease
  renders the chosen provider, and `APP__KAFKA__BROKER_URL` uses the Redpanda
  service (`<project>-kafka:9093`) or the Strimzi bootstrap service
  (`<project>-kafka-kafka-bootstrap:9092`).
- `feature_bucket_notifications` prompt (under managed Kafka, default `false`):
  when `feature_s3` is also enabled, the app-data `ObjectBucketClaim` declares
  its Rook `CephObjectStore` identity and a `put` notification. The chart
  renders a `CephBucketTopic`, a `CephBucketNotification`, and the
  `<project>-app-data-put` Kafka topic; the HelmRelease adds an `s3-events`
  KafkaSource and a Trigger filtered on that source, routing the S3 payload to
  the app. `ceph_object_store_name`/`ceph_object_store_namespace` identify the
  Rook object store. Requires Rook's notification CRDs, the managed Kafka
  cluster, and the plaintext/no-auth listener; Kind fallbacks drop the path.
- `kafka_managed_cluster` prompt (under `event_source_kafka`, default `false`):
  the app chart renders a Redpanda `Redpanda` cluster + source `Topic`, a Knative
  Kafka `Broker` and `Trigger`, and a `KafkaSource` that derives its bootstrap
  from the managed cluster (`<project>-kafka.<namespace>.svc.cluster.local:9093`)
  and sinks to the Broker. The app's `APP__KAFKA__BROKER_URL` points at
  `<project>-kafka:9093`. Broker PVCs use `kafka_storage_class` (default
  `ceph-block`; empty falls back to the cluster default). Managed mode also ships
  `deploy/kyverno/policyexception.yaml` for the operator's privileged `tuning`
  init container; `deploy/dev/app-overlay` reverts to the local Kafka
  StatefulSet for `make local-up`.
- `axum-cloudevents` and `axum-cloudevents-macros` now have unit tests covering
  structured/binary extraction, header and metadata parsing, error-to-HTTP
  mapping, and the `CloudEventTagged` derive.
- Integration suites under `tests/integration/` are compiled into the
  `integration` test target, and CI runs them against live Redis, RustFS, and
  PostgreSQL containers (`--ignored --test-threads=1`).
- CI gates for `cargo fmt --check`, a release-profile build of the all-features
  project, and the standalone CloudEvents crates.
- Root governance files: `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`,
  issue templates, and a pull-request template.

### Changed

- Managed Redpanda no longer sets
  `config.cluster.auto_create_topics_enabled`. The `ksvc` chart owns topic
  lifecycle (`kafka.cluster.topics.create: true`), and `ksvc` 2.0.0 rejects the
  provider override while chart-managed topics are enabled.
- Template version is declared in `cargo-generate.toml` (`[template] version`).
- `postgres_storage_class` now sets the CNPG `Cluster`'s `storage.storageClass`.
- `docs/TESTING.md`, `docs/FAQ.md`, and `scripts/README.md` describe the current
  Kind-based workflow instead of the removed local E2E shell suite.

### Fixed

- `LICENSE` is MIT, matching `Cargo.toml` and the README (it previously carried
  the Unlicense text).
- The Docker `HEALTHCHECK` uses `curl`, which is installed in the runtime image
  (`wget` was never present, so every container reported unhealthy).
- Flagger's documented metric-template variables survive generation (wrapped in
  Liquid raw tags), so the `target`, `namespace`, and `interval` placeholders
  reach the cluster intact.
- The generated README documents the real Kind workflow and no longer links to
  `docker-compose.yaml` or files that do not exist.
- `cargo-generate.toml` ignore entries point at real paths, and
  template-internal files (`AGENTS.md`, research notes, CI-only workflows) no
  longer leak into generated projects.
- `CloudEventTagged` accepts the documented
  `#[cloud_event_type("...")]` form, and binary mode is detected from any
  `ce-*` header, so a missing `ce-id` reports `MissingHeader` instead of a JSON
  parse error.
- GitHub Actions no longer float on `master`/`main`/`latest` refs, and mixed
  majors are aligned across workflows.

### Removed

- The vendored `crates/axum-cloudevents` and `crates/axum-cloudevents-macros`
  sources, their standalone lockfiles, and the `cloudevents-crates` CI job. The
  crates now live in their own repository and are published to Kellnr.
- Stale local test tooling that referenced deleted manifests:
  `scripts/test-template-matrix.sh`, `scripts/test-template-e2e-local.sh`,
  `scripts/cleanup-e2e-local.sh`, `scripts/validate-knative-service.sh`, the
  `tests/e2e/` suite, `tests/TEST_PLAN.md`, and
  `.github/workflows/LOCAL_TESTING_QUICK_REF.md`. End-to-end coverage lives in
  CI (`template-e2e-test.yaml`).

## [1.0.0] - 2026-11-03

First tagged release. The template generates a Rust 2024 / Axum 0.8 service that
deploys to Knative Serving through FluxCD, with every optional feature behind a
`cargo-generate` prompt.

### Supported feature matrix

Generation prompts (all default to `false` unless noted):

| Prompt | What it adds |
|--------|--------------|
| `feature_s3` | S3/RustFS storage via OpenDAL, `ObjectBucketClaim`-sourced credentials |
| `feature_postgres` | CloudNativePG cluster, TLS + SCRAM, embedded sqlx migrations, item CRUD |
| `postgres_pooler` (default `true`) | PgBouncer `Pooler` in transaction mode, routed via `APP__POSTGRES__HOST` |
| `feature_kafka` | Non-blocking CloudEvents publishing with Prometheus metrics |
| `event_source_kafka` | Knative `KafkaSource` with a dead-letter-queue handler |
| `feature_cron` | Knative `PingSource` scheduled work (`dev.knative.sources.ping`) |
| `feature_flagger` | Flagger canary with Prometheus success-rate, p99, and custom gates |
| `feature_gha_runner` | ARC runner scale set with a Docker-in-Docker sidecar |
| `feature_cluster_smoke` | Post-merge workflow that verifies the deployed revision |
| `enable_image_updates` | Flux `ImageRepository`/`ImagePolicy`/`ImageUpdateAutomation` |
| `custom_domain` | `ClusterDomainClaim` + `DomainMapping` |
| `git_auth_secret` / `image_pull_secret` | SSH deploy key and private-registry pull secret |

Infrastructure and tooling:

- Knative Serving v1.20.0 (Kourier), FluxCD `HelmRelease` rendering the local
  `deploy/chart` wrapper around the `ksvc` chart 1.0.0.
- CloudNativePG 1.28.0 + Barman Cloud plugin 0.11.0 installed cluster-wide by
  Flux, with `ScheduledBackup` retention per environment (7/14/30 days).
- Local Kind lifecycle (`make local-up`, `make dev-restart`, `make dev-logs`,
  `make local-down`) with Redis, RustFS, Kafka, and the observability stack.
- `make bootstrap <env>` / `make deploy <env>` for GitOps bootstrap, and
  `make git-auth` for private repositories.

Compatibility contract:

- CI generates and validates 12 feature combinations
  (`generate-and-validate` matrix) and runs 5 live Kind + Knative deployments
  (`template-e2e-test.yaml`: `with-s3`, `with-gha-runner`, `with-flagger`,
  `with-postgres`, `with-cron`).
- Rust 1.92+ (MSRV) on the 2024 edition; toolchain pinned in
  `rust-toolchain.toml`.
- cargo-generate >= 0.23.0.

Out of scope for 1.0.0 (tracked in the backlog, not blocking the tag):

- JWT authentication (#118) and the event idempotency guard (#120).
- Kubernetes Pod Security Standards enforcement (#119); the Trivy image scan
  gate does ship in the generated `ci.yaml`/`release.yaml`.
- Optional components that are not yet implemented: schema registry (#144),
  cosign + Kyverno verification (#132), Strimzi dev operator (#131), KEDA
  lag-based autoscaling (#130), Redis caching (#126), Knative config tuning
  (#124), External Secrets Operator (#121), shared observability component
  (#122).

`feature_cron` (PR #163) is **in** 1.0.0: it ships as the `feature_cron` prompt
with a Knative `PingSource`.

### Added

- Complete Rust + Knative + FluxCD template with optional S3, Kafka (publisher
  and event source), PostgreSQL with backups, scheduled work, canary releases,
  self-hosted runners, and post-deploy smoke verification.
- OpenTelemetry tracing (B3 propagation), Prometheus metrics, health endpoints,
  rate limiting, request-ID propagation, and security headers.
- Generation matrix, full-stack validation, and live E2E CI workflows.
- Documentation suite under `docs/`, including deployment, storage, PostgreSQL,
  Kafka, Flagger, scheduled work, and runbooks.

### Security

- SOPS support for secret management (`.sops.yaml.example`).
- Non-root container, read-only-friendly manifests, and documented hardening in
  `docs/SECURITY.md`.
- CI Trivy scans and optional Kubernetes Pod Security checks in the generated
  workflows.

## Release checklist

Before tagging:

- [ ] `main` is green (`Template Generate & Validate`, `E2E Tests`,
      `Naming Convention Tests`)
- [ ] Bump `[template] version` in `cargo-generate.toml`
- [ ] Add the dated section to this file
- [ ] `cargo fmt --all -- --check` and `cargo clippy -- -D warnings` pass in the
      generated all-features project
- [ ] Tag: `git tag -a vX.Y.Z -m "Release vX.Y.Z"` and `git push origin vX.Y.Z`
- [ ] Publish the GitHub release with the supported feature matrix
