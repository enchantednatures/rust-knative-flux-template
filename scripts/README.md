# Scripts Directory

Utility scripts for local development, bootstrapping, and manifest validation.

## Directory Structure

```
scripts/
├── bootstrap-git-auth.sh         # Create the Flux SSH deploy-key Secret
├── add-service.sh                # Generate a thin service sub-template member
├── add-dataflow-service.sh       # Generate a Timely Dataflow service member
├── cargo-generate-version.sh     # Central cargo-generate version pin/minimum
├── check-cargo-generate-version.sh # Preflight cargo-generate version check
├── install-cargo-generate.sh     # Install the pinned cargo-generate CLI
├── check-cargo-generate-pin.sh   # CI guard for the cargo-generate pin (template only)
├── test-cargo-generate-tooling.sh # Offline tests for the tooling scripts (template only)
├── generate-project.sh           # Preflight + cargo generate wrapper (template only)
├── setup-github-runners.sh       # Register the ARC runner scale set secrets
├── opencode-command.sh           # Expand an OpenCode CI command template
├── install-gh.sh                 # Install the GitHub CLI when the runner lacks it
├── test-opencode-command.sh      # Checks for the OpenCode template wrapper
├── update-from-template.sh       # Re-render + three-way merge template changes
├── check-manifest-warnings.sh    # Fail on Cargo unused-dependency warnings
├── validate-postgres-manifests.sh # Validate CloudNativePG manifests
└── dev/                          # Local Kind lifecycle
    ├── setup-kind.sh             # Create the Kind cluster + local registry
    ├── install-knative.sh        # Install Knative Serving + Kourier
    ├── install-knative-eventing.sh # Install Eventing core (PingSource)
    ├── install-knative-kafka.sh  # Install Knative Kafka controller
    ├── install-keda.sh           # Install KEDA + enable Kafka autoscaler
    ├── deploy-infrastructure.sh  # Deploy Redis, RustFS, Kafka
    ├── deploy-observability.sh   # Deploy Jaeger, Prometheus, OTel
    ├── deploy-postgres.sh        # Deploy the CNPG cluster
    ├── build-and-deploy.sh       # Build the image and deploy the Knative service
    └── port-forward.sh           # Port-forward every service
```

## Quick Start

Use the Makefile for the normal workflow; the scripts are the implementation.

```bash
# Start the full environment (cluster + infrastructure + app)
make local-up

# Application logs, status, redeploy
make dev-logs
make dev-status
make dev-restart

# Tear down
make local-down
```

See the [main README](../README.md) for every Makefile target,
[docs/DEVELOPMENT.md](../docs/DEVELOPMENT.md) for the workflow, and
[docs/GENERATION.md](../docs/GENERATION.md) for the pinned cargo-generate
version, `--values-file` flag, and TOML `[values]` format used by every
generation script.

## Script Documentation

### Bootstrap

#### `bootstrap-git-auth.sh`

Creates the `flux-system` SSH deploy-key Secret used by the Flux
`GitRepository` for private repositories. Invoked by `make git-auth`.

#### `cargo-generate-version.sh`

Single source of truth for the exact pinned `cargo-generate` version and the
template minimum. Sourced by the installer, preflight check, and CI guard.

#### `install-cargo-generate.sh`

Installs the exact pinned CLI (0.25.1) into
`${CARGO_HOME:-$HOME/.cargo}/bin` from the checksum-verified GitHub release
asset, falling back to an exact-version `cargo install`. No-op when that version
is already installed. Invoked by `make bootstrap-cargo-generate` and CI.

#### `check-cargo-generate-version.sh`

Preflight run by `generate-project.sh`, `add-service.sh`,
`update-from-template.sh`, and CI. Fails fast with the bootstrap command when
`cargo-generate` is missing or older than 0.23.14; invoked directly by
`make check-cargo-generate`.

Template-only companions (not shipped):

- `check-cargo-generate-pin.sh` — fails CI if the central pin drifts from
  `cargo-generate.toml`, `service-template/cargo-generate.toml`, docs, or
  workflows.
- `test-cargo-generate-tooling.sh` — offline tests for the preflight,
  bootstrap no-op, unsupported-platform cargo install fallback, and generation
  wrapper.
- `generate-project.sh` — preflights the CLI and forwards to `cargo generate`.

#### `setup-github-runners.sh`

Creates the `github-auth-secret` the ARC runner scale set needs. Only relevant
when the project was generated with `feature_gha_runner`.

#### `opencode-command.sh`

Expands a `.opencode/commands/*.md` template for CI. `opencode run` does not
expand slash commands, so the generated OpenCode workflow uses `--print` to get
the prompt and `--meta` for the command's `agent`/`model` frontmatter. Run
`test-opencode-command.sh` after changing the wrapper.

#### `update-from-template.sh`

Re-renders the template with `.cargo-generate/values.toml` at two refs (the
recorded release as the base, the target ref as theirs) and three-way merges the
result into the checkout. Preview by default; `--apply` writes it. Driven by the
`make template-update` target. Template-only companion scripts (not shipped):

- `check-template-values.sh` — Template-only CI guard: the hook's placeholder
  list and version constants match `cargo-generate.toml`; checked-in values files
  (`template-values*.toml`, `ci/template-values*.toml`, `presets/*.toml`) use the
  TOML `[values]` format, known placeholders, and valid types/choices/regexes,
  with every active conditional placeholder present, and no active
  docs/workflows/scripts use the legacy values-file flag. `--values <file>`
  validates one values file; `--fix` rewrites the hook list/version. Requires
  Python 3.11+ (or the `tomli` package).
- `test-template-values.sh` — end-to-end test for the snapshot, validation, and
  update flow.
- `generate-from-preset.sh` — thin wrapper mapping `lean` to the root
  `template-values.toml` and other names to `presets/<name>.toml`; validates the
  preset name, overrides `project_name`, and runs through `generate-project.sh`.
- `test-presets.sh` — renders the lean values file and every preset with
  `--silent`, runs `cargo check --workspace`, asserts the feature/workload file
  surface, proves Deployment suppression with Knative-only flags forced on, and
  smoke-tests the wrapper's `--list`, path rejection, and name override.

### Development Scripts

#### `dev/setup-kind.sh`
Creates a Kind cluster with a local registry on `localhost:5001`.

#### `dev/install-knative.sh`
Installs Knative Serving v1.20.0 with the Kourier ingress.

#### `dev/install-knative-eventing.sh`
Installs Knative Eventing core and the PingSource CRD (needed by
`feature_cron`; `event_source_kafka` uses `install-knative-kafka.sh`, which
installs Eventing core too). Requires cluster-admin.

#### `dev/install-knative-kafka.sh`
Installs Knative Eventing core plus the Kafka controller and KafkaSource data
plane (needed by `event_source_kafka` on Knative workloads). Honors an existing
`KUBECONFIG`.

#### `dev/install-keda.sh`
Installs KEDA via its pinned upstream manifest and enables Knative Eventing's
`controller-autoscaler-keda` feature flag in `config-kafka-features`
(`feature_keda`). Requires the Knative Eventing Kafka controller to be
installed first; invoked by `make local-up` and `make dev-keda`.

#### `dev/deploy-infrastructure.sh`
Deploys Redis, RustFS, and (when enabled) Kafka, then creates the RustFS
buckets and the claim-named Secret/ConfigMap.

#### `dev/deploy-observability.sh`
Deploys Jaeger, Prometheus, and the OpenTelemetry collector.

#### `dev/deploy-postgres.sh`
Deploys the CloudNativePG operator resources and the PostgreSQL cluster.

#### `dev/build-and-deploy.sh`
Builds the Docker image, pushes it to the local registry, renders the chart
with the dev overlay values, and applies the Knative service.

#### `dev/port-forward.sh`
Port-forwards every service for local access:

- Application: http://localhost:8080
- Jaeger: http://localhost:16686
- Prometheus: http://localhost:9090
- RustFS console: http://localhost:9001

### Service generation

#### `add-service.sh`

Detects the generated project's manifests and renders `service-template` into
`services/<slug>`, appending the workspace member, registering dev/staging/prod
overlays (and optional Flux image resources), and writing
`services/<slug>/.cargo-generate/values.toml`. Supports `--dry-run`,
`--probe-cluster`, and `--force`.

#### `add-dataflow-service.sh`

Companion generator for Timely Dataflow Kafka stream-processing services. It
delegates to `add-service.sh --template dataflow-template` so detection,
validation, overlay registration, and snapshot logic are shared. It supports
direct `rdkafka` or Knative `KafkaSource` ingestion, Knative or Deployment
workloads (with `minScale >= 1` for stateful Knative workers), and an optional
`--lakehouse` path (DataFusion + Iceberg REST/Gravitino + OpenDAL, query
endpoint disabled by default). See [docs/DATAFLOW_SERVICE.md](../docs/DATAFLOW_SERVICE.md).

### Validation

#### `check-manifest-warnings.sh`
Runs `cargo check --workspace --all-targets` and fails when Cargo reports unused
dependencies (normal, workspace, build, or dev). Extra arguments are forwarded,
so CI runs it once with default features and once with `--all-features`. It
first self-tests against a temporary crate with a known-unused local path
dependency, ensuring a Cargo toolchain that does not emit the lint fails loudly
instead of making the gate a no-op.

#### `validate-postgres-manifests.sh`
Validates the CloudNativePG manifests (Cluster, ObjectStore, ScheduledBackup)
and the per-environment patches. Run by CI for every `feature_postgres` row.

#### `test-namespace-isolation.sh`
Template-authoring regression test (issue #262): generates a project with a
non-default target namespace, adds `flux-system` Role/RoleBinding resources at
the base and service-overlay levels, renders all overlays, and asserts the RBAC
stays in `flux-system` while app resources stay in the target namespace.

## E2E Testing

There is no local E2E runner any more; the suites that used to live in
`scripts/` drifted out of sync with the manifests and were removed. End-to-end
coverage runs in CI:

- `.github/workflows/template-generate-and-validate.yaml` — generation matrix,
  lint, build, release build, overlay/chart render, and the live-infra
  integration suites.
- `.github/workflows/template-e2e-test.yaml` — Kind + Knative deploy per
  scenario with health/event/storage assertions.

## Troubleshooting

**Docker not running:**
```bash
# Linux
sudo systemctl start docker
# macOS: start Docker Desktop
```

**Script not executable:**
```bash
chmod +x ./scripts/dev/*.sh
```

**Port conflicts:**
```bash
lsof -i :5001        # local registry
docker stop kind-registry-dev
```

**Out of disk space:**
```bash
docker system prune -a -f
make local-down
```

## Contributing

When adding a new script:

1. Make it executable: `chmod +x script.sh`
2. Add a shebang: `#!/usr/bin/env bash`
3. Use `set -euo pipefail`
4. Add usage documentation in comments
5. Update this README and expose it through a Makefile target

## Related Documentation

- [Main README](../README.md)
- [Development Guide](../docs/DEVELOPMENT.md)
- [Testing Guide](../docs/TESTING.md)
- [Makefile](../Makefile)
