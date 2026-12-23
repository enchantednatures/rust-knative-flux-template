# Upgrading Guide

Guide for upgrading {{ project_name }} template and projects generated from it.

## Table of Contents

- [Template Versioning](#template-versioning)
- [Template Inputs Snapshot](#template-inputs-snapshot)
- [Upgrading the Template](#upgrading-the-template)
- [Upgrading Generated Projects](#upgrading-generated-projects)
- [Breaking Changes](#breaking-changes)
- [Migration Guide](#migration-guide)

---

## Template Versioning

### Version Format

Template uses Semantic Versioning: `MAJOR.MINOR.PATCH`

- **MAJOR**: Breaking changes requiring manual migration
- **MINOR**: New features, backwards-compatible
- **PATCH**: Bug fixes, backwards-compatible

### Current Version

The template version is declared in `cargo-generate.toml`:

```toml
[template]
version = "1.0.0"                # template release (this repo)
cargo_generate_version = ">=0.23.14"   # minimum cargo-generate CLI
```

`version` is template metadata (cargo-generate ignores unknown keys), and is
bumped with each tagged release. `cargo_generate_version` is the minimum CLI
version the config schema requires. The CLI flag and values-file format are
standardized in [docs/GENERATION.md](GENERATION.md): use `--values-file` with a
TOML `[values]` table.

The template CI pins and tests cargo-generate 0.25.1 (minimum 0.23.14). The
single source of truth is `scripts/cargo-generate-version.sh`. Generated
projects install it with `make bootstrap-cargo-generate`; `make template-update`
and `make add-service` run the preflight and fail fast with that command when
the CLI is missing or older than 0.23.14.

The release version is mirrored in two additional places, kept in sync by
`scripts/check-template-values.sh` (run it in CI and before tagging):

- `TEMPLATE_VALUES_VERSION` in `post-generate.rhai` — recorded in every project's
  `.cargo-generate/values.toml` as the snapshot version;
- `service-template/cargo-generate.toml` — recorded in every service snapshot.

The post-generation hook (or `scripts/add-service.sh` for services) records that
version, so a project's `make template-update` uses `v<version>` as the
three-way merge base. Tag releases accordingly (the helper warns and degrades to
a two-way report when the tag is missing, e.g. for projects generated from an
unreleased branch).

### Generated project versions

A generated project starts at `0.1.0` in both `Cargo.toml` and
`deploy/chart/Chart.yaml`; those follow the *generated project's* release
cadence, which is independent of the template's `[template] version`. Bump them
with the project's first release, not when regenerating.

Generate non-interactively from a values file:

```bash
# Lean project (every feature off); see template-values.toml in the template repo
cargo generate --path <template> --name my-service \
  --values-file template-values.toml --silent --allow-commands

# Minimal profile (no optional scaffolding; see below)
cargo generate --path <template> --name my-service \
  --values-file template-values-minimal.toml --silent --allow-commands

# All features; see ci/template-values-full.toml
cargo generate --path <template> --name my-service \
  --values-file ci/template-values-full.toml --silent --allow-commands
```

### Minimal Generation Profile

Set the generation profile placeholder to `minimal` (or use the
`template-values-minimal.toml` values-file preset) for a small event consumer or
processor with no demo/example scaffolding:

```toml
[values]
generation_profile = "minimal"
```

The default profile (`generation_profile = "default"`) is unchanged. The
minimal profile **keeps** the core production surface: health endpoints
(`/health/live`, `/health/ready`), `/metrics`, tracing/observability, graceful
shutdown, configuration, the CloudEvents sink, feature-gated handlers and
manifests for selected features/workload, and the deploy manifests for the
selected workload.

It **omits**:

- Pact contract tests (`tests/contract_tests.rs`, `pact_consumer`,
  `pact_models`, and the contract-test-only `reqwest` dependency; `reqwest` is
  kept for Deployment-mode stream tests);
- Criterion benchmarks (`benches/`, `criterion`, and the `[[bench]]` target);
- property-based tests (`tests/property_tests.rs`, `proptest`) and the demo
  validation helpers (`src/handlers/validation.rs`, `regex`, `once_cell`);
- OpenAPI/Swagger (`utoipa`, `utoipa-swagger-ui`, `ApiDoc`,
  `/swagger-ui`, `/api-docs/openapi.json`, and the `utoipa` annotations);
- the demo `/api/v1/hello` handler (`src/handlers/api.rs`, its route and tests).

Added services inherit the profile: `make add-service` passes
`generation_profile = "minimal"` to the service template, so new services also
omit OpenAPI/Swagger and the `/api/v1/hello` demo.

Core tests (`tests/health_test.rs`, `tests/events_test.rs`,
`tests/tracing_spans_test.rs`, and feature-gated suites) still run. CI renders
the minimal profile and runs its tests on every pull request.

### Finding Latest Version

```bash
# Check GitHub releases
gh release list --repo enchantednatures/rust-knative-flux-template

# Or check git tags
git tag --list 'v*'
```

---

## Template Inputs Snapshot

Generation records every answer in `.cargo-generate/values.toml` (commit it):

```toml
[template]
version = "1.0.0"      # template release the project was rendered from
name = "my-service"    # the --name input (decides the crate name)

[values]
project_name = "my-service"
feature_postgres = true
# …every answered placeholder, including the conditional ones
```

The file is ordinary TOML with a `[values]` table (plus metadata in `[template]`
that cargo-generate ignores) and is read by `cargo generate --values-file`, so a
project can always be re-rendered non-interactively (see
[docs/GENERATION.md](GENERATION.md)):

```bash
cargo generate --path <template> \
  --name "$(awk -F'"' '/^name = /{print $2}' .cargo-generate/values.toml)" \
  --values-file .cargo-generate/values.toml \
  --silent --allow-commands --destination /tmp/regenerated
```

`make template-update` does this for you and merges the result (see
[Option 1](#option-1-make-template-update-recommended)).

Notes:

- Editing a value changes **future** regenerations only; it does not modify the
  current project. Disabling a feature also does not delete files that were
  already generated — generate fresh for structural changes.
- Services added with `make add-service` record their own
  `services/<slug>/.cargo-generate/values.toml`, including the `--name` that
  decides the service crate name.
- No prompt asks for a secret, and the snapshot is committed. If you add a
  secret-bearing prompt to a fork, exclude its value from the snapshot.
- Projects generated before this feature have no snapshot; generate once from
  the template (or write the file by hand) to opt in.

---

## Upgrading the Template

### For Template Maintainers

#### 1. Update Template Version

Edit `cargo-generate.toml`:
```toml
[template]
version = "1.1.0"  # Update this and tag the release
```

#### 2. Update CHANGELOG.md

```markdown
## [1.0.0] - 2024-01-15

### Added
- New feature X
- Update dependency Y

### Changed
- Modified behavior Z

### Fixed
- Bug fix A

### Breaking Changes
- Breaking change B (see migration guide)
```

#### 3. Update Documentation

- Update `README.md` if needed
- Update `docs/API.md` if API changed
- Update `docs/CONFIGURATION.md` if config changed

#### 4. Create Release

```bash
# Commit changes
git add .
git commit -m "chore: bump template to v1.0.0"

# Tag release
git tag -a v1.0.0 -m "Release v1.0.0"

# Push to GitHub
git push origin main
git push origin v1.0.0

# Create GitHub release
gh release create v1.0.0 \
  --title "Release v1.0.0" \
  --notes "See CHANGELOG.md for details"
```

---

## Upgrading Generated Projects

### Option 1: `make template-update` (Recommended)

**When to use**: any template update — the helper three-way merges, so your
edits survive.

The helper re-renders the template twice with `.cargo-generate/values.toml`:

- **base**: the release recorded in the snapshot (`v<version>` tag)
- **theirs**: the ref you update to (default: the recorded `template_ref`)

and merges `base → theirs` into your checkout. Files you never touched are
replaced, files you changed are merged (or kept), and upstream deletions are
applied only when the file is unmodified locally.

```bash
git switch -c template-update          # work on a branch; the helper never commits
make template-update                   # preview: summary + nothing written
make template-update ARGS='--diff'     # preview with the per-file patch
make template-update APPLY=1           # merge into the working tree
```

Useful switches:

```bash
make template-update REF=v1.2.0        # update to a specific template ref
make template-update ROOT_ONLY=1       # skip services/<slug> updates
make template-update NAME=orders-api   # only services/orders-api
make template-update ARGS='--base-ref v1.0.0'   # override the merge base
```

> **Trust the template ref.** The helper runs
> `cargo generate --allow-commands` on the fetched template, which executes the
> template's `post-generate.rhai` hook. Only update to refs you trust (the
> upstream repository, a release tag, or a commit you have reviewed). A
> malicious template ref can run arbitrary code in your checkout.

Every service with a snapshot is updated too (`services/<slug>`), and its
recorded version advances so the next update starts from the right base.

**After applying**:

```bash
git diff                               # review; resolve '<<<<<<<' markers
cargo fmt --all
cargo test
{% if env_dev or env_local %}
kubectl kustomize deploy/overlays/dev  # manifests still render
{% endif %}
```

> **Explicit overlay namespaces (breaking update):** newer template releases
> remove the global `namespace:` transformer from
> `deploy/overlays/{dev,staging,prod}/kustomization.yaml` and
> `services/<slug>/deploy/overlays/*/kustomization.yaml`. Template-shipped
> app resources already declare `metadata.namespace` explicitly, and
> cross-namespace resources (such as RBAC intended for `flux-system`) now keep
> the namespace written in their manifest. If you added your own namespaced
> resources under `deploy/base`, a component, or an overlay that relied on the
> old transformer, add `metadata.namespace` to each of them before/after
> applying the update; otherwise they render without a namespace and land in
> the Flux/default namespace. Verify with `kubectl kustomize
{% if env_dev or env_local %}
> deploy/overlays/dev | grep -B2 -A2 'kind:'` (or inspect the rendered
{% endif %}
> `metadata.namespace` values).

If the template added a placeholder that has no default, the render fails with a
concise "Missing value for placeholder `<key>`" hint naming the key to add to
`.cargo-generate/values.toml`; re-run after adding it.

Requires `git` and `cargo-generate >= 0.23.14` (pinned tested version 0.25.1;
install it with `make bootstrap-cargo-generate`; CI pins `0.25.1`, see
[docs/GENERATION.md](GENERATION.md)). The script checks the version before
rendering, refuses to write over a dirty worktree unless you pass
`ARGS='--force'`, and never commits.

### Option 2: Re-generate and diff by hand

**When to use**: you want to inspect a completely fresh render, or the merge
base tag is unavailable.

```bash
cargo generate --path <template> \
  --name "$(awk -F'"' '/^name = /{print $2}' .cargo-generate/values.toml)" \
  --values-file .cargo-generate/values.toml \
  --silent --allow-commands --destination /tmp/regenerated

diff -ruN --exclude=.git --exclude=target /tmp/regenerated/my-service .
```

Copy over the files you want to take, or use `git merge-file` per file with the
previous release's render as the base.

### Option 3: Manual Migration

**When to use**:
- Major version changes
- Many breaking changes
- Established project with many customizations

**Process**:

#### Step 1: Review Breaking Changes

Check `CHANGELOG.md` in template repository:
```bash
git clone https://github.com/your-org/rust-knative-flux-template.git
cd rust-knative-flux-template
cat CHANGELOG.md
```

Look for:
- `### Breaking Changes`
- `### Deprecated`
- `### Removed`

#### Step 2: Update Dependencies

Edit `Cargo.toml`:
```toml
[dependencies]
# Update to new versions
axum = "0.7"
tokio = { version = "1.35", features = ["full"] }
{% if feature_s3 %}opendal = "0.45"
{% endif %}
# etc...
```

Update dependencies:
```bash
cargo update
```

#### Step 3: Update Configuration

**If configuration changed**, update config files:

**Old** (`config/development.toml`):
```toml
[s3]
endpoint = "http://rustfs:9000"
```

**New**:
```toml
{% if feature_s3 %}[s3]
endpoint = "http://rustfs:9000"
region = "us-east-1"  # New required field
{% endif %}
```

#### Step 4: Update Code

**If API changed**, update your handlers:

**Old**:
```rust
pub async fn upload_handler(
    State(state): State<AppState>,
    body: String,
) -> impl IntoResponse {
    state.storage.write("file.txt", body.as_bytes()).await
}
```

**New**:
```rust
pub async fn upload_handler(
    State(state): State<AppState>,
    body: Bytes,  // Changed from String
) -> impl IntoResponse {
    state.storage.write("file.txt", body.to_vec()).await
}
```

#### Step 5: Update Kubernetes Manifests

**If deployment changed**, update manifests.

**Explicit namespaces instead of an overlay `namespace:` transformer**:

App overlays no longer set a global `namespace:` field. Every app-scoped
resource must carry `metadata.namespace` explicitly, and cross-namespace
resources keep their manifest namespace.

{% if env_dev or env_local %}
**Old** (`deploy/overlays/dev/kustomization.yaml`):
{% endif %}
```yaml
namespace: my-service
resources:
  - ../../base
```

**New**:
```yaml
# No global namespace transformer: app-scoped resources declare
# metadata.namespace explicitly, so cross-namespace RBAC keeps its own.
resources:
  - ../../base
```

For each namespaced resource you added to `deploy/base`, a component, or an
overlay, add the target namespace (for example `namespace: my-service` under
`metadata`). Services added with `make add-service` already patch the namespace
onto their `HelmRelease` and `Database`. Re-render with `kubectl kustomize
{% if env_dev or env_local %}
deploy/overlays/dev` and confirm every app resource reports the expected
{% endif %}
`metadata.namespace`.

**HelmRelease `services` key (projects generated before the ksvc 0.6.6 bump)**:

Earlier template revisions used an empty-string key (`services.""`) for the app. The ksvc chart now rejects an empty `sink`, and `kafka.sources.*.sink` must reference a non-empty `services` key, so the app moved to a named `services.app` key with `nameOverride: ""` (which keeps the Knative Service name equal to `fullnameOverride`).

**Old** (`deploy/base/helmrelease.yaml`):
```yaml
services:
  "":
    scaling:
      minScale: 1
      maxScale: 10
```

**New**:
```yaml
services:
  app:
    nameOverride: ""
    scaling:
      minScale: 5  # New value
      maxScale: 10
```

If the project uses a Kafka source, point its sink at the new key in the same HelmRelease:
```yaml
kafka:
  sources:
    <topic>:
      sink: "app"
```

Every overlay patch that targets the old key must change with it: replace `services.""` with `services.app` and add `nameOverride: ""` under it in `deploy/overlays/*/kustomization.yaml`. Then re-render to confirm the overlays still build:
```bash
{% if env_dev or env_local %}
kubectl kustomize deploy/overlays/dev
{% endif %}
```

#### Step 6: Update Tests

**If testing changed**, update test files:

**Old**:
```rust
#[tokio::test]
async fn test_upload() {
    let response = client.post("/api/upload", body).await;
    assert_eq!(response.status(), 200);
}
```

**New**:
```rust
#[tokio::test]
async fn test_upload() {
    let response = client
        .post("/api/upload")
        .header("Content-Type", "application/json")  // New required
        .body(body)
        .await;
    assert_eq!(response.status(), 201);  // Changed status code
}
```

#### Step 7: Run Full Test Suite

```bash
# Format code
cargo fmt

# Run linting
cargo clippy -- -D warnings

# Run unit tests
cargo test

# Start services for integration tests
{% if env_local %}
make local-up
{% endif %}

# Run integration tests
cargo test -- --ignored --nocapture

# Cleanup
{% if env_local %}
make local-down
{% endif %}
```

#### Step 8: Deploy to Staging

```bash
# Build and push image
docker build -t my-registry/my-service:v2.0 .
docker push my-registry/my-service:v2.0

# Deploy to staging
{% if env_staging %}
kubectl apply -k deploy/overlays/staging
{% endif %}

# Verify deployment
kubectl get pods -n my-service-staging
kubectl logs deployment/my-service -n my-service-staging
```

#### Step 9: Test in Production

```bash
# Deploy to production
{% if env_prod %}
kubectl apply -k deploy/overlays/prod
{% endif %}

# Monitor
kubectl get pods -n my-service-prod
kubectl logs deployment/my-service -n my-service-prod

# Verify functionality
curl https://my-service.example.com/health/live
```

---

## Breaking Changes

### Example Breaking Change: v1.0.0 → v2.0.0

**Summary**:
- Removed `/api/list` endpoint
- Added required `region` to S3 configuration
- Changed upload endpoint from POST `upload` to POST `/api/upload`
- Updated minimum Rust version from 1.75 to 1.92

**Migration Required**:
```bash
# 1. Update code using /api/list
# Find: GET /api/list
# Replace with: GET /api/objects

# 2. Update S3 config
# Add to config/[env].toml:
[s3]
region = "us-east-1"

# 3. Update upload endpoint calls
# Find: POST http://service/upload
# Replace with: POST http://service/api/upload
```

---

## Migration Guide

### From v0.x to v1.0.0

#### 1. Rust Toolchain

**Update Rust**:
```bash
rustup update stable
rustup default stable

# Verify version
rustc --version  # Should be 1.94+
```

#### 2. Dependencies

**Update Cargo.toml**:
```toml
[dependencies]
axum = "0.7"  # Upgraded from 0.6
tokio = { version = "1.35", features = ["full"] }
{% if feature_s3 %}
opendal = "0.45"  # Upgraded from 0.40
{% endif %}
```

**Run**:
```bash
cargo update
cargo build
```

#### 3. Configuration

**Update `config/default.toml`**:
```toml
# Add new telemetry config
[telemetry]
sampler = "always"  # New field

{% if feature_s3 %}# Add S3 region
[s3]
region = "us-east-1"  # New required field
{% endif %}
```

#### 4. Code Changes

**Update handlers**:

**Old** (v0.x):
```rust
use axum::extract::State;

pub async fn handler(State(state): State<AppState>) {
    // ...
}
```

**New** (v1.0.0):
```rust
use axum::extract::State;

#[instrument]  // Add tracing
pub async fn handler(State(state): State<AppState>) {
    // ...
}
```

#### 5. Tests

**Update integration tests**:

**Old**:
```rust
#[tokio::test]
async fn test_endpoint() {
    let client = Client::new();
    let response = client.get("http://localhost:8080/health/live")
        .send()
        .await;
}
```

**New**:
```rust
#[tokio::test]
#[ignore]  # Ignored by default, run with --ignored
async fn test_endpoint() {
    let client = Client::new();
    let response = client.get("http://localhost:8080/health/live")
        .send()
        .await
        .expect("Request failed");
    
    assert_eq!(response.status(), 200);
}
```

---

## Rollback Plan

### If Upgrade Fails

**Immediate Rollback**:
```bash
# Rollback Kubernetes deployment
kubectl rollout undo deployment/my-service -n my-service-prod

# Verify rollback
kubectl get pods -n my-service-prod
kubectl logs deployment/my-service -n my-service-prod
```

**Git Rollback**:
```bash
# Create rollback branch
git checkout -b rollback-v1.0.0 v1.0.0

# Push and deploy
git push origin rollback-v1.0.0
{% if env_prod %}
kubectl apply -k deploy/overlays/prod
{% endif %}
```

### Test Rollback

```bash
# Verify health
curl https://my-service.example.com/health/live
curl https://my-service.example.com/health/ready

# Run smoke tests
# ... test critical functionality ...
```

---

## Upgrading Checklist

Before upgrading:
- [ ] Review CHANGELOG.md for breaking changes
- [ ] Create a branch: `git switch -c template-update`
- [ ] Commit all current work (the helper refuses a dirty worktree)
- [ ] Snapshot exists: `.cargo-generate/values.toml`

During upgrade:
- [ ] `make template-update` — review the preview
- [ ] `make template-update APPLY=1` — merge
- [ ] Resolve any `<<<<<<<` conflict markers
- [ ] Update Rust toolchain
- [ ] Update Cargo.toml dependencies
- [ ] Update configuration files
- [ ] Update code for breaking changes
- [ ] Update Kubernetes manifests
- [ ] Run `cargo update`
- [ ] Run `cargo build`
- [ ] Run `cargo test`
- [ ] Run integration tests

After upgrade:
- [ ] Deploy to staging
- [ ] Verify staging deployment
- [ ] Run smoke tests
- [ ] Monitor logs and metrics
- [ ] Deploy to production
- [ ] Verify production deployment
- [ ] Monitor for 24 hours
- [ ] Delete backup branch if stable

---

## Getting Help

### If Migration Fails

1. **Check logs**:
```bash
kubectl logs deployment/my-service -n my-service-prod
```

2. **Review migration guide**: See specific version migration section above
3. **Check GitHub issues**: Search for similar problems
4. **Create issue**: Include error logs, version numbers, and steps

### Requesting Help

When requesting help, include:

**Environment**:
```bash
rustc --version
cargo --version
kubectl version --client
docker --version
```

**Configuration**:
```bash
cat config/production.toml
# Sanitize secrets!
```

**Error Logs**:
```bash
kubectl logs deployment/my-service -n my-service-prod --tail=100
```

---

## Additional Resources

- **CHANGELOG**: See `CHANGELOG.md` in template repository
- **Template Issues**: https://github.com/your-org/rust-knative-flux-template/issues
- **Migration Discussions**: Check GitHub Discussions
- **Contributing**: See `docs/CONTRIBUTING.md`

