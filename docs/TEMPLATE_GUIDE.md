# Cargo-Generate Template Improvements Guide

This document explains how the 9 improvements work within the cargo-generate template system.

## 🎯 Template Overview

This is a **cargo-generate template** that creates production-ready Rust microservices for Knative + FluxCD deployments. The improvements are embedded in the template using Liquid syntax and will be correctly processed when users run:

```bash
cargo generate --git https://github.com/your-org/rust-knative-flux-template
```

## ✅ Improvements & Template Compatibility

### 1. Structured Logging with Contextual Fields
**Template Status:** ✅ Fully Compatible

**How it works:**
- Uses standard Rust code with `tracing` macros
- No Liquid conditionals needed for basic logging
- Feature-gated sections use `{% if feature_kafka %}` syntax

**Generated Output:**
```rust
// In the generated project
tracing::info!(
    event_id = %event_id,
    partition = partition,
    offset = offset,
    topic = %topic,
    "Event published to Kafka successfully"
);
```

---

### 2. Request ID Propagation
**Template Status:** ✅ Fully Compatible

**Template Features:**
- `{{ crate_name }}` placeholder in doc comments for proper crate naming
- Standard Rust code - no feature flags required
- Works in all generated projects regardless of selected features

**Generated Output:**
```rust
// middleware.rs in generated project
use my_service::middleware::request_id_middleware;
```

---

### 3. Input Validation with Validator Crate
**Template Status:** ✅ Fully Compatible

**Template Features:**
- `{{ crate_name }}` in doc test examples
- Validation module always included (security is mandatory)
- Uses `validator` crate with derive macros

**Generated Output:**
```rust
// In generated project
#[derive(Deserialize, ToSchema, Validate)]
pub struct HelloQuery {
    #[validate(length(min = 1, max = 100))]
    pub name: Option<String>,
}
```

---

### 4. Rate Limiting
**Template Status:** ✅ Fully Compatible

**Template Features:**
- Always included (security/performance feature)
- Uses `governor` and `tower_governor` crates
- Configurable in generated code

**Generated Output:**
```rust
// In generated project's routes.rs
let governor_conf = Arc::new(
    rate_limit_config()
        .finish()
        .expect("Failed to build rate limiter configuration")
);
```

---

### 5. Property-Based Testing
**Template Status:** ✅ Fully Compatible

**Template Features:**
- Uses `{{ crate_name }}` for imports in test code
- Feature-gated CloudEvent tests: `{% if feature_kafka %}`
- Tests are in `tests/` directory (integration tests)

**Generated Output:**
```rust
// In generated project's tests/property_tests.rs
use my_service::handlers::validation::is_safe_name;

proptest! {
    #[test]
    fn test_safe_name_validation(name in "[a-zA-Z0-9\\s\\-_]{1,100}") {
        prop_assert!(is_safe_name(&name));
    }
}
```

---

### 6. Contract Testing
**Template Status:** ✅ Fully Compatible

**Template Features:**
- Uses `{{ crate_name }}` for Pact consumer names
- Feature-gated storage tests: `{% if feature_s3 %}`
- Standard Pact tests work in all generated projects

**Generated Output:**
```rust
// In generated project's tests/contract_tests.rs
let pact = PactBuilder::new("consumer-service", "my_service")
    .interaction("a request for hello", "", |mut i| async move {
        // ...
    })
    .await;
```

---

### 7. Chaos Testing Integration
**Template Status:** ✅ Fully Compatible

**Template Features:**
- Uses `{{ project_name }}` for Kubernetes resource names
- Uses `{{ project_name | replace: "_", "-" }}` for Kubernetes labels
- Properly handles hyphen/underscore conversion for K8s compatibility

**Generated Output:**
```yaml
# In generated project's tests/chaos/litmus-chaos-tests.yaml
metadata:
  name: my-service-pod-delete
  namespace: litmus
spec:
  appinfo:
    applabel: 'app.kubernetes.io/name=my-service'
```

---

### 8. Benchmark Tests
**Template Status:** ✅ Fully Compatible

**Template Features:**
- Uses `{{ crate_name }}` for benchmark imports
- Feature-gated S3 benchmarks: `{% if feature_s3 %}`
- Feature-gated Kafka benchmarks: `{% if feature_kafka %}`
- Criterion configuration in `Cargo.toml.liquid`

**Generated Output:**
```rust
// In generated project's benches/handler_benchmarks.rs
use my_service::handlers::validation::is_safe_name;

criterion_group!(benches, benchmark_hello_handler, benchmark_validation);
criterion_main!(benches);
```

---

### 9. Security Headers Middleware
**Template Status:** ✅ Fully Compatible

**Template Features:**
- Standard Rust code - no feature flags needed
- `{{ crate_name }}` in doc comments
- Always included (security is mandatory)

**Generated Output:**
```rust
// In generated project's middleware.rs
response.headers_mut().insert(
    "X-Content-Type-Options",
    HeaderValue::from_static("nosniff"),
);
```

---

## 📦 Dependencies in Template

### Cargo.toml.liquid Structure

```toml
[dependencies]
# ... existing dependencies ...

# Validation - NEW
validator = { version = "0.20", features = ["derive"] }

# Rate Limiting - NEW
governor = "0.8"
tower_governor = "0.7"

# Utilities - NEW
regex = "1.0"
once_cell = "1.0"

{% if feature_kafka %}
# Kafka dependencies (unchanged)
{% endif %}

{% if feature_s3 %}
# S3 dependencies (unchanged)
{% endif %}

[dev-dependencies]
# ... existing dev-dependencies ...

# Property-based testing - NEW
proptest = "1.0"

# Contract testing - NEW
pact_consumer = "0.10"
pact_models = "1.0"

# Benchmarking - NEW
criterion = { version = "0.5", features = ["async_tokio"] }

# Benchmark configuration - NEW
[[bench]]
name = "handler_benchmarks"
harness = false
```

---

## 🎨 Template File Structure

```
template/
├── src/
│   ├── lib.rs                          # Added: middleware module export
│   ├── middleware.rs                   # NEW: Request ID & security headers
│   ├── routes.rs                       # Modified: Added rate limiting
│   ├── handlers/
│   │   ├── api.rs                      # Modified: Added validation
│   │   ├── mod.rs                      # Modified: Added validation module
│   │   └── validation.rs               # NEW: Input validation
│   ├── error.rs                        # Modified: Added Validation/RateLimit errors
│   └── ...
├── tests/
│   ├── property_tests.rs               # NEW: Proptest tests
│   ├── contract_tests.rs               # NEW: Pact tests
│   └── chaos/
│       └── litmus-chaos-tests.yaml     # NEW: Chaos experiments
├── benches/
│   └── handler_benchmarks.rs           # NEW: Criterion benchmarks
├── Cargo.toml.liquid                   # Modified: Added dependencies
└── IMPROVEMENTS_SUMMARY.md             # NEW: Documentation
```

---

## 🔧 Template Variables Used

| Variable | Usage | Example |
|----------|-------|---------|
| `{{ crate_name }}` | Rust crate name (snake_case) | `my_service` |
| `{{ project_name }}` | Project name (user input) | `my-service` or `my_service` |
| `{% raw %}{{ project_name \| replace: "_", "-" }}{% endraw %}` | Kubernetes-compatible name | `my-service` |
| `{% if feature_kafka %}` | Conditional Kafka code | Feature flag |
| `{% if feature_s3 %}` | Conditional S3 code | Feature flag |
| `{{ flagger_prometheus_url_staging }}` | Prometheus URL for staging custom metric gate | `http://prometheus.observability.svc.cluster.local:9090` |
| `{{ flagger_prometheus_url_prod }}` | Prometheus URL for prod custom metric gate | same (dev-only default; set per cluster) |
| `flagger_load_tester_{namespace,service_name,scheme,port,path}` | `flagger.loadTester.*` k6 load-tester URL | `flagger-system` / `k6-loadtester` / `http` / `80` / `/launch-test` |
| `flagger_load_test_{smoke_path,path,smoke_timeout,timeout}` | `services.app.flagger.loadTest.*` k6 paths/timeouts | `/health/live`, `/health/live`, `1m`, `5m` |

---

## 📦 Generation Presets

The template ships tested, non-interactive values presets:

| Preset | Values file | Workload | Features |
|--------|-------------|----------|----------|
| `lean` | root `template-values.toml` | Knative | Default profile, no optional infrastructure features |
| `knative-kafka` | `presets/knative-kafka.toml` | Knative | Kafka publishing + event source (external broker by default) |
| `deployment-kafka` | `presets/deployment-kafka.toml` | Deployment | Kafka publishing, Deployment rollout/PDB/Service, no Knative-only artifacts |

The separate `minimal` generation profile (`generation_profile = "minimal"`,
`template-values-minimal.toml`) strips optional scaffolding; it is distinct from
the default-profile lean preset. Presets include `generation_profile = "default"`
so they remain valid when that placeholder is available.

`cargo-generate` does not have a native preset/profile flag, so the thin wrapper
maps a preset name to its values file, rejects path-like names, overrides
`project_name` with the requested project name through the central
`scripts/generate-project.sh` preflight, and runs silently:

```bash
./scripts/install-cargo-generate.sh
./scripts/generate-from-preset.sh --list
./scripts/generate-from-preset.sh lean my-service
./scripts/generate-from-preset.sh knative-kafka events-api
./scripts/generate-from-preset.sh deployment-kafka worker-api
```

Equivalent direct invocation:

```bash
cargo generate --path . --name my-service \
  --values-file template-values.toml --silent --allow-commands
```

Presets are excluded from generated projects. `scripts/check-template-values.sh`
validates `template-values*.toml`, `ci/template-values*.toml`, and
`presets/*.toml` against `cargo-generate.toml` using a real condition parser
(known keys, types, choices, regexes, active conditionals) and supports
`--values <file>`. `scripts/test-presets.sh` renders every preset in CI, runs
`cargo check --workspace`, asserts feature-file presence, and proves Deployment
suppression with a derived values file that turns Knative-only flags on.

---

## 🚀 Generation Examples

### Example 1: Basic Service (No Optional Features)

```bash
cargo generate --git https://github.com/your-org/rust-knative-flux-template
# Project name: my-service
# Features: none selected
```

**Generated Includes:**
- ✅ Structured logging
- ✅ Request ID propagation
- ✅ Input validation
- ✅ Rate limiting (100 req/sec)
- ✅ Security headers
- ✅ Property-based tests
- ✅ Contract tests
- ✅ Benchmarks
- ❌ Kafka-specific tests (skipped via `{% if feature_kafka %}`)
- ❌ S3-specific tests (skipped via `{% if feature_s3 %}`)

### Example 2: Service with Kafka

```bash
cargo generate --git https://github.com/your-org/rust-knative-flux-template
# Project name: event-processor
# Features: feature_kafka=true
```

**Generated Includes:**
- ✅ All base improvements
- ✅ Kafka event publishing
- ✅ Kafka-specific property tests
- ✅ Kafka-specific benchmarks
- ✅ CloudEvent validation tests

### Example 3: Service with S3

```bash
cargo generate --git https://github.com/your-org/rust-knative-flux-template
# Project name: file-service
# Features: feature_s3=true
```

**Generated Includes:**
- ✅ All base improvements
- ✅ S3 storage operations
- ✅ S3-specific property tests
- ✅ S3-specific benchmarks
- ✅ Storage endpoint contract tests

---

## 🪶 Minimal Generation Profile

`generation_profile = "minimal"` (preset: `template-values-minimal.toml`)
produces a lean service without optional scaffolding while keeping the
production surface.

- **Kept**: `/health/live`, `/health/ready`, `/metrics`, the CloudEvents sink,
  tracing/observability, graceful shutdown, configuration, feature-gated
  handlers/manifests for selected features and workload, core tests
  (`health_test`, `events_test`, `tracing_spans_test`, plus feature suites), and
  the deploy manifests for the selected workload.
- **Omitted**: Pact contract tests and `pact_consumer`/`pact_models` plus the
  contract-test-only `reqwest`, Criterion benches and `criterion`/`[[bench]]`,
  property tests and `proptest`, `src/handlers/validation.rs` plus
  `regex`/`once_cell`, OpenAPI/Swagger (`utoipa`, `utoipa-swagger-ui`,
  `ApiDoc`, `/swagger-ui`, `/api-docs/openapi.json`, and doc annotations), and
  the demo `/api/v1/hello` handler (`src/handlers/api.rs`, route, tests).
- The default profile output is unchanged. The template CI matrix renders a
  `minimal` scenario, asserts the omitted files/dependencies, and runs the
  generated tests. `scripts/check-template-values.sh --fix` records the
  `generation_profile` placeholder in the snapshot list.

---

## 🧪 Testing the Template

### 1. Generate Test Project

```bash
# Install the pinned cargo-generate CLI (0.25.1; minimum 0.23.14)
./scripts/install-cargo-generate.sh

# Generate a test project
cargo generate --path ./rust-knative-flux-template --name test-service
```

Non-interactive runs use `--values-file` with a TOML `[values]` table; see
[docs/GENERATION.md](GENERATION.md) for the minimum CLI version, migration note,
and values-file format.

### 2. Verify Generated Code Compiles

```bash
cd test-service
cargo check
cargo test
cargo bench
```

### 3. Verify Template Syntax

```bash
# Check for any Liquid syntax errors
cargo generate --path ./rust-knative-flux-template --name syntax-test \
  --values-file ./rust-knative-flux-template/template-values.toml --silent --allow-commands
```

---

## 🪝 Post-Generation Hook

The template ships a `post-generate.rhai` hook, registered in `cargo-generate.toml`:

```toml
[hooks]
post = ["post-generate.rhai"]
```

After template expansion, the hook runs in the expanded project directory and:

1. Runs `cargo fmt --all` to format all generated code
2. Removes the `target/` directory (so build artifacts are not copied into the generated project)
3. Records the generation inputs in `.cargo-generate/values.toml` (see below)

Clippy is deliberately **not** run in the hook: a cold `cargo clippy` compiles
the whole crate graph and can block generation for minutes. CI enforces it.

### Failure Semantics (Non-Blocking)

Every step is wrapped in a Rhai `try/catch`. A failure is printed as a `⚠️` warning but **never aborts generation** — a flaky toolchain or missing system library in CI will still produce a complete project. The generated project's own CI pipeline (and the template's `template-generate-and-validate` workflow matrix) enforce `cargo fmt --check` and `cargo clippy -- -D warnings` afterwards, so problems cannot go unnoticed.

### CLI Requirements

The hook executes system commands via `system::command`. cargo-generate requires `--allow-commands` to run them:

```bash
# CI / non-interactive (required with --silent — silent mode cannot prompt)
cargo generate --path . --name my-service \
  --values-file template-values.toml --silent --allow-commands

# Interactive (prompts for approval without the flag)
cargo generate --path . --name my-service
```

Without `--allow-commands` in a non-interactive environment, cargo-generate denies the commands and generation fails. All template CI workflows (`template-generate-and-validate`, `template-e2e-test`, `naming-convention-tests`, `dev-setup-validation`) pass `--allow-commands`.

### cargo-generate v0.23.x Hook Lifecycle Notes

Hooks behavior changed across cargo-generate versions. Verified against the supported range (required `>=0.23.14` in `cargo-generate.toml`; array placeholders in conditionals need 0.23.14+). See [docs/GENERATION.md](GENERATION.md) for the values-file contract:

- **Hook scripts must NOT be listed in `[template] ignore`.** cargo-generate deletes ignored files *before* post hooks run, so an ignored hook script fails with "file not found" and aborts generation. Hook files are excluded from template rendering and removed from the generated output automatically — ignoring them is unnecessary (and harmful).
- Post hooks run **after** Liquid expansion and **before** the output is copied to the destination directory, with the working directory set to the expanded project. Commands see fully-substituted file names and real project structure.
- Files created or modified by post hooks are **not re-scanned** for `{{ }}` template variables (expansion is already complete). Pre hooks run *before* expansion — do not run `cargo` build/clippy in pre hooks; artifacts created there would be scanned as templates and fail generation.
- cargo-generate copies everything (except `.git`) from its working copy into the final project, which is why the hook deletes `target/` before finishing.

### Generation Inputs Snapshot

Every generated project gets `.cargo-generate/values.toml`, written by
`post-generate.rhai`, and every service gets
`services/<slug>/.cargo-generate/values.toml`, written by `scripts/add-service.sh`.
The file is committed and is what `make template-update` feeds back to
`cargo generate --values-file`.

How the root snapshot is produced:

- The hook walks `TEMPLATE_VALUES_PLACEHOLDERS` (an explicit list between
  `// BEGIN/END TEMPLATE VALUES PLACEHOLDERS` markers) and writes a key only when
  `variable::is_set(name)` is true. That set is exactly the answered/defined
  placeholders, so conditional prompts (`postgres_*`, `cron_*`,
  `kafka_managed_*`, the scaling keys, Deployment-mode keys) are captured without
  duplicating any condition from `cargo-generate.toml`.
- The list must be explicit: cargo-generate's Rhai API exposes `variable::get`
  and `variable::is_set` but no enumeration.
- The engine only ships Rhai's "basic string" package, so TOML escaping is a
  manual `len`/`sub_string` loop (`template_values_escape`).
- `[template] version` is the `TEMPLATE_VALUES_VERSION` constant and
  `[template] name` is cargo-generate's `project-name` built-in. The latter
  matters: `--name` decides `crate_name`, which is independent of the
  `project_name` answer, and re-rendering with the wrong name would change the
  crate name.
- `.cargo-generate/.gitkeep` ships in the template solely so the directory exists
  when the hook writes (Rhai's `file` module cannot create directories); the hook
  deletes it afterwards.

Guards (CI): `scripts/check-template-values.sh` verifies that the hook list
matches every placeholder in `cargo-generate.toml` (names, order, no duplicates),
that `TEMPLATE_VALUES_VERSION` and `service-template/cargo-generate.toml`'s
version match `[template] version`, and that `.gitkeep` exists. It also resolves
the conditionals for each checked-in preset (`template-values.toml` and
`ci/template-values*.toml`), requiring every active placeholder to be supplied
with the right type, choice and regex and rejecting unknown keys. Run
`scripts/check-template-values.sh --fix` after adding or renaming a placeholder
to regenerate the list and sync the versions; validate an ad-hoc values file or
snapshot with `scripts/check-template-values.sh --values <file>`.

Version bump checklist (they must move together):

1. `[template] version` in `cargo-generate.toml`
2. `TEMPLATE_VALUES_VERSION` in `post-generate.rhai`
3. `[template] version` in `service-template/cargo-generate.toml`

`scripts/test-template-values.sh` is the end-to-end test: it generates a project,
re-renders from the snapshot (byte-identical), runs `add-service`, and simulates a
template release to exercise `scripts/update-from-template.sh` (merge, local-edit
preservation, crate-name preservation, overlay-registration preservation,
conflicts, version advance, and the service no-op case). The update helper
itself ships to generated projects behind `make template-update`.

Rules when editing the template:

- Adding, renaming or removing a placeholder requires
  `scripts/check-template-values.sh --fix` (CI fails otherwise).
- Conditional placeholders need no extra work: the hook records whatever was
  defined.
- Never add a prompt whose answer is a secret — the snapshot is committed.
- Do not delete `.cargo-generate/.gitkeep` from the template.

---

## 📋 Pre-Deployment Checklist

Before publishing the template:

- [ ] All `{% raw %}{{ variable }}{% endraw %}` syntax is valid Liquid
- [ ] Feature conditionals use correct syntax: `{% if feature_name %}`
- [ ] All new files are included in the template
- [ ] `scripts/check-template-values.sh` passes (placeholder list + version sync + presets)
- [ ] `scripts/test-template-values.sh` passes (snapshot round trip + update flow)
- [ ] `scripts/test-presets.sh` passes (every preset renders and matches its feature surface)
- [ ] Generated code compiles without errors
- [ ] Generated tests pass
- [ ] Benchmarks run successfully
- [ ] Documentation is accurate

---

## 🎓 Best Practices for Template Users

### For Template Authors:

1. **Always use `{{ crate_name }}`** for Rust imports in doc comments
2. **Use feature conditionals** for optional functionality
3. **Test generation** with all feature combinations
4. **Keep dependencies minimal** - only add what's needed

### For Template Users:

1. **Choose features wisely** - each feature adds dependencies
2. **Review generated code** - understand what you're getting
3. **Run tests immediately** - verify the generated project works
4. **Customize rate limits** - adjust for your use case

---

## 🔗 Related Documentation

- [IMPROVEMENTS_SUMMARY.md](./IMPROVEMENTS_SUMMARY.md) - Detailed improvement descriptions
- [cargo-generate documentation](https://cargo-generate.github.io/cargo-generate/)
- [Liquid template syntax](https://shopify.github.io/liquid/)

---

## 💡 Tips for Generated Projects

### Adjusting Rate Limits

Edit `src/routes.rs` in your generated project:

```rust
pub fn rate_limit_config() -> GovernorConfigBuilder<InMemoryState, DefaultClock, NoOpMiddleware> {
    GovernorConfigBuilder::default()
        .per_second(1000)  // Increase for high-traffic services
        .burst_size(100)
        .use_headers()
}
```

### Customizing Security Headers

Edit `src/middleware.rs` in your generated project:

```rust
// Add custom headers
response.headers_mut().insert(
    "X-Custom-Header",
    HeaderValue::from_static("my-value"),
);
```

### Running Chaos Tests

In your generated project:

```bash
# Install Litmus
kubectl apply -f https://litmuschaos.github.io/litmus/litmus-operator-v3.0.0.yaml

# Run chaos tests
kubectl apply -f tests/chaos/litmus-chaos-tests.yaml
```

---

**Note:** The YAML errors shown in `deploy/base/helmrelease.yaml` and `tests/chaos/litmus-chaos-tests.yaml` are expected - they contain Liquid template syntax that will be processed by cargo-generate before being used as YAML.
