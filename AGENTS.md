# Agent Guidelines for Rust Knative Flux Template

This document provides essential information for AI coding agents working in this repository.

## Build, Lint, and Test Commands

### Building
```bash
# Development build
cargo build

# Production build (optimized)
cargo build --release

# Build for musl target (matches Docker)
cargo build --release --target x86_64-unknown-linux-musl

# Check compilation without building
cargo check
```

### Linting and Formatting
```bash
# Format all code (required before commits)
cargo fmt --all

# Check formatting without applying
cargo fmt --all -- --check

# Run Clippy with strict warnings
cargo clippy --all-targets --all-features -- -D warnings

# Auto-fix Clippy suggestions where possible
cargo clippy --fix --allow-dirty --allow-staged
```

### Testing
```bash
# Run all tests
cargo test

# Run all tests with verbose output
cargo test -- --nocapture

# Run a single test by name
cargo test test_liveness_endpoint

# Run tests matching a pattern
cargo test health

# Run tests in a specific file
cargo test --test health_test

# Run with all features enabled
cargo test --all-features

# Run ignored tests (like integration tests)
cargo test -- --ignored

# Run specific test with output
cargo test test_readiness_endpoint -- --nocapture --test-threads=1
```

### Development Workflow
```bash
# Start local development environment (Kind + Knative + all services)
make local-up

# Watch for changes and re-run tests
cargo watch -x test

# Rebuild and redeploy application after changes
make dev-restart

# View application logs
make dev-logs

# Stop development environment
make local-down
```

## Naming Conventions

### Project Name Handling

The template uses consistent naming conventions across Rust code, Kubernetes resources, and Docker images:

**Key Principle**: Kubernetes and Docker require hyphens, Rust prefers underscores. The template normalizes this during generation.

#### Template Generation (cargo-generate)

When generating a project, the template automatically handles naming:

- **User input** (project_name): Can use any format
  - `"my-service"` (hyphens)
  - `"my_service"` (underscores)
  - `"myservice"` (single word)

- **Generated names**:
  - **Cargo.toml crate name** (`crate_name`): Automatically converted to snake_case (underscores)
    - Example: `"my_service"`, `"myservice"`
    - Used in: Binary names, Rust module paths, internal code
  
  - **Kubernetes service name** (`project_name | replace: "_", "-"`): Normalized to kebab-case (hyphens)
    - Example: `"my-service"`, `"myservice"`
    - Used in: Knative service names, Docker image tags, K8s resource labels
    - **Critical**: Knative services CANNOT contain underscores - violations cause `ImagePullBackOff` errors

#### Template Files

Files that handle name normalization:

- **Makefile.liquid**: Templated with `PROJECT_NAME` (hyphens) and `CRATE_NAME` (underscores)
  - `PROJECT_NAME := {{ project_name | replace: "_", "-" }}`
  - `CRATE_NAME := {{ crate_name }}`

- **scripts/dev/build-and-deploy.sh.liquid**: Hardcoded service and binary names at generation time
  - `SERVICE_NAME="{{ project_name | replace: "_", "-" }}"`  (for Docker tags, Kubernetes)
  - `CRATE_NAME="{{ crate_name }}"`  (for binary verification)

- **deploy/base/helmrelease.yaml**: Flux HelmRelease that deploys the app through the local `deploy/chart` Helm chart (which wraps the `ksvc` chart dependency)
  - `metadata.name: {{ project_name | replace: "_", "-" }}`
  - `fullnameOverride: "{{ project_name | replace: '_', '-' }}"` sets the Knative service name
- **deploy/chart/Chart.yaml**: Chart name uses `{{ project_name | replace: "_", "-" }}`

#### Common Issues and Solutions

**Issue**: `ImagePullBackOff` when deploying to Knative
- **Cause**: Image tag name doesn't match Knative service name (usually underscores vs hyphens)
- **Solution**: Ensure templated scripts use `PROJECT_NAME` for Kubernetes and `CRATE_NAME` for Rust

**Issue**: Docker image tag doesn't match Kustomization reference
- **Cause**: Build script extracts name from Cargo.toml at runtime (gets underscores), but Kustomization expects hyphens
- **Solution**: Use templated build script that has names baked in at generation time

**Issue**: Knative service won't start with name containing underscores
- **Cause**: Knative spec forbids underscores in service names
- **Solution**: Always use hyphens in Kubernetes resource names (automatic with this template)

#### Testing Naming Conventions

Run the naming convention e2e tests to verify correct behavior:

```bash
# GitHub Actions workflow tests all naming styles:
# - kebab-case: test-service
# - snake_case: test_service
# - single-word: testservice

# Tests verify:
# ✓ Crate name matches Cargo.toml
# ✓ Knative service name uses hyphens (no underscores)
# ✓ Docker image tag uses hyphens
# ✓ Makefile PROJECT_NAME uses hyphens
# ✓ Build script correctly handles SERVICE_NAME and CRATE_NAME
```

#### Why This Matters

This naming normalization prevents a critical class of deployment failures:

1. **Kubernetes Constraint**: Service names must match DNS subdomain rules (`[a-z0-9]([-a-z0-9]*[a-z0-9])?`)
   - Hyphens are allowed, underscores are NOT

2. **Docker Convention**: Image tags should use hyphens for consistency
   - Underscores work but violate conventions

3. **Rust Convention**: Crate names use underscores in Cargo.toml
   - This is the Rust package naming standard

The template bridges these conventions so generated projects work seamlessly across all layers.

## Code Style Guidelines

### File Organization
- **Workspace layout**: The generated project is a Cargo workspace. The first service is the root package (`Cargo.toml` holds both `[package]` and `[workspace]`); shared crates live in `crates/` (workspace members); additional services are added under `services/<name>/` by `make add-service` and appended to `[workspace].members` explicitly.
- **Modules**: Organize by domain (handlers/, config.rs, state.rs, error.rs, observability.rs)
- **One module per file**: Use `mod.rs` for public re-exports
- **lib.rs**: Public API exports; main.rs is application entry point only

### Import Style
```rust
// Standard library
use std::sync::Arc;
use std::time::Duration;

// External crates (alphabetical)
use axum::{extract::State, Json};
use serde::{Deserialize, Serialize};
use tokio::signal;

// Internal modules (relative or crate-level)
use crate::config::Config;
use crate::error::AppError;
use crate::state::AppState;
```

### Naming Conventions
- **Types**: `PascalCase` (e.g., `AppState`, `HealthResponse`)
- **Functions**: `snake_case` (e.g., `create_router`, `init_telemetry`)
- **Constants**: `SCREAMING_SNAKE_CASE` (e.g., `MAX_RETRIES`)
- **Lifetimes**: Short, descriptive (e.g., `'a`, `'static`)
- **Generic types**: Single uppercase letter or descriptive (e.g., `T`, `TState`)

### Type Usage
```rust
// Always use explicit types for public APIs
pub fn process_data(input: &str) -> Result<String, AppError> { }

// Use Option<T> for optional values, never null-like patterns
pub struct Config {
    pub name: Option<String>,  // Good
}

// Use Result<T, E> for fallible operations
pub async fn connect() -> Result<Connection, AppError> { }

// Derive common traits where applicable
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct User {
    pub id: String,
}
```

### Error Handling
```rust
// Use thiserror for custom error types
#[derive(Error, Debug)]
pub enum AppError {
    #[error("Redis error: {0}")]
    Redis(#[from] redis::RedisError),
    
    #[error("Configuration error: {0}")]
    Config(String),
}

// Propagate errors with ? operator
pub async fn fetch_data() -> Result<Data, AppError> {
    let conn = connect().await?;
    let data = conn.get("key").await?;
    Ok(data)
}

// Log errors before returning
tracing::error!(error = %e, "Failed to connect");
Err(AppError::Internal(e.to_string()))

// Never use .unwrap() or .expect() in production code
// Use proper error handling or provide safe defaults
```

### Documentation
```rust
/// Brief one-line description
///
/// Longer description with more context.
///
/// # Arguments
///
/// * `key` - Description of parameter
/// * `data` - Description of parameter
///
/// # Returns
///
/// Returns `Ok(())` on success, `Err(AppError)` on failure
///
/// # Errors
///
/// Returns error if connection fails or timeout occurs
///
/// # Example
///
/// ```ignore
/// let result = upload_file("key", &data).await?;
/// ```
pub async fn upload_file(key: &str, data: &[u8]) -> Result<(), AppError> {
    // Implementation
}
```

### Async/Await Patterns
```rust
// Use async for I/O operations (network, file, database)
pub async fn fetch_user(id: &str) -> Result<User, AppError> { }

// Don't use async for pure computation
pub fn calculate_hash(data: &[u8]) -> String { }

// Use tokio::spawn for concurrent tasks
let handle = tokio::spawn(async move {
    process_data().await
});
```

### Axum Handler Patterns
```rust
// Use State extractor for shared state
pub async fn handler(
    State(state): State<AppState>,
    Json(payload): Json<Request>,
) -> Result<Json<Response>, AppError> {
    // Handler logic
    Ok(Json(response))
}

// Return Results, implement IntoResponse for custom errors
impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        // Convert error to HTTP response
    }
}
```

### Observability Patterns
```rust
// Use structured logging with tracing
tracing::info!(user_id = %id, "Processing user request");
tracing::error!(error = %e, "Operation failed");

// Add OpenAPI documentation to handlers
#[utoipa::path(
    get,
    path = "/api/v1/users/{id}",
    tag = "Users",
    responses(
        (status = 200, description = "Success", body = User),
        (status = 404, description = "Not found")
    )
)]
pub async fn get_user(/* ... */) -> Result<Json<User>, AppError> { }
```

### Instrumentation with #[instrument]

Use the `#[instrument]` macro from `tracing` to automatically create spans for function entry/exit:

```rust
use tracing::instrument;

// Basic usage - auto-captures function name and parameters
#[instrument]
pub async fn process_data(id: String) -> Result<Data, AppError> {
    // Span created automatically
}

// Skip complex parameters (State, large structs)
#[instrument(skip(state, event))]
pub async fn handler(
    State(state): State<AppState>,
    event: CloudEvent<T>,
) -> Result<Response, AppError> { }

// Extract specific fields from complex parameters
#[instrument(
    skip(event),
    fields(
        event_id = %event.id(),
        event_type = %event.r#type()
    )
)]
pub async fn handle_event(event: CloudEvent<T>) -> Response { }

// Set custom trace level (default: info)
#[instrument(level = "debug")]
pub async fn health_check() -> bool { }

// Auto-log errors on Result::Err
#[instrument(err)]
pub async fn fallible_operation() -> Result<T, AppError> { }

// Record computed values in span
#[instrument(fields(computed_key = tracing::field::Empty))]
pub async fn storage_op() -> Result<(), AppError> {
    let key = generate_key();
    tracing              tracing::Span::current().record("computed_key", &key.as_str());
    // ...
}
```

**When to use `#[instrument]`:**
- ✅ All public async functions (handlers, business logic)
- ✅ Functions that represent logical operations
- ✅ Any function you'd manually add entry/exit logging to

**When NOT to use `#[instrument]`:**
- ❌ `main()` and application lifecycle functions
- ❌ Pure synchronous utility functions (unless complex)
- ❌ Functions called in tight loops (performance impact)
- ❌ Test functions

**Keep explicit `tracing::` calls for:**
- Progress logging within a function (debug/info events)
- Error logging with additional context
- Business-significant events (not just function entry/exit)

### Sub-spans with `.instrument()`

`#[instrument]` only covers functions in this repository. Third-party futures
(sqlx queries, OpenDAL operations, Redis commands, rdkafka sends) cannot be
annotated, so create a child span and instrument the future:

```rust
use tracing::Instrument;

let span = tracing::info_span!(
    "db.upsert_item",
    otel.kind = "client",
    db.system.name = "postgresql",
    db.operation.name = "upsert",
    db.collection.name = "items",
);
sqlx::query_as::<_, Item>("...")
    .bind(&key)
    .fetch_one(pool)
    .instrument(span)
    .await?;
```

Rules for new endpoints:

- The `http.request` root span is created once by `TraceLayer` +
  `observability::make_http_span`. Do not create another request span.
- Name handler spans `handler.<name>` and dependency spans
  `<system>.<operation>` (for example `db.get_item`, `s3.put_object`,
  `kafka.publish_task`).
- `tokio::spawn` does not inherit the current span. Create the child span
  **before** spawning and call `.instrument(span)` on the spawned future.
- Declare fields that are recorded after span creation with
  `tracing::field::Empty` (for example `request_id`, `partition`, `offset`).
- Use OpenTelemetry semantic-convention field names where they exist
  (`http.request.method`, `url.path`, `db.system.name`, `messaging.system`).
- Do not log full request or event payloads in span fields; record sizes or
  identifiers instead.
- `/metrics` is excluded from tracing. Health dependency checks are emitted at
  debug level; handler and user-facing dependency spans are info level.

## Testing Patterns

```rust
// Unit tests in same file
#[cfg(test)]
mod tests {
    use super::*;
    
    #[test]
    fn test_sync_function() {
        assert_eq!(add(2, 2), 4);
    }
    
    #[tokio::test]
    async fn test_async_function() {
        let result = async_operation().await;
        assert!(result.is_ok());
    }
}

// Integration tests in tests/ directory
#[tokio::test]
async fn test_endpoint() {
    let state = common::create_test_state().await;
    let app = routes::create_router(state);
    let server = TestServer::new(app).unwrap();
    
    let response = server.get("/health/live").await;
    assert_eq!(response.status_code(), 200);
}
```

## Kafka Event Publishing Patterns

When Kafka event publishing is enabled (`feature_kafka = true`), use these patterns:

### Non-Blocking Event Publishing from Handlers

Publish events asynchronously without blocking HTTP responses:

```rust
use std::sync::Arc;

pub async fn my_handler(
    State(state): State<AppState>,
    Json(payload): Json<MyRequest>,
) -> Json<MyResponse> {
    // Handle the request
    let response = MyResponse { /* ... */ };

    // Publish event to Kafka (non-blocking via tokio::spawn)
    if let Some(publisher) = &state.kafka_publisher {
        let publisher = Arc::clone(publisher);
        let broker_url = publisher.config.broker_url.clone();
        let topic = publisher.config.topic.clone();

        tokio::spawn(async move {
            let event = crate::handlers::kafka::create_dummy_event(
                &publisher.config,
                "/api/v1/my-handler"
            );
            let event_id = event.id().to_string();

            match publisher.publish(&event).await {
                Ok((partition, offset)) => {
                    tracing::debug!(
                        event_id = %event_id,
                        partition = partition,
                        offset = offset,
                        "Event published"
                    );
                }
                Err(e) => {
                    let (error_type, error_context) = e.context();
                    tracing::error!(
                        error = %e,
                        error_type = %error_type,
                        error_context = %error_context,
                        event_id = %event_id,
                        broker = %broker_url,
                        topic = %topic,
                        "Failed to publish event"
                    );
                    // Note: HTTP response already sent, error logged for monitoring
                }
            }
        });
    }

    // Return 200 OK immediately, regardless of event publishing result
    Json(response)
}
```

### Distributed Tracing for Event Publishing

The `KafkaPublisher::publish()` method is instrumented with:

```rust
#[tracing::instrument(
    skip(self, event),
    fields(
        event_id = %event.id(),
        topic = %self.config.topic,
        event_type = %event.type_(),
        source = %event.source()
    ),
    err(Debug)
)]
pub async fn publish(&self, event: &CloudEvent) -> Result<(i32, i64), KafkaError> {
    // Implementation...
}
```

This automatically creates spans with:
- **event_id**: Unique event identifier (searchable in Jaeger)
- **topic**: Kafka topic name
- **event_type**: CloudEvents type
- **source**: Handler path or source
- **partition** & **offset**: Added on success for audit trails
- **error details**: Captured on failure for debugging

View in Jaeger by searching for operation name `KafkaPublisher::publish`.

### Error Handling Patterns

Always handle publishing errors gracefully:

```rust
// Pattern 1: Log and ignore (safe for non-critical events)
match publisher.publish(&event).await {
    Ok(_) => tracing::info!("Event published"),
    Err(e) => {
        let (error_type, ctx) = e.context();
        tracing::warn!(error_type, error_context = ctx, "Event publish failed");
        // Handler continues normally - user gets 200 OK
    }
}

// Pattern 2: Log with context for monitoring
if let Err(e) = publisher.publish(&event).await {
    let (error_type, ctx) = e.context();
    tracing::error!(
        error = %e,
        error_type = %error_type,
        error_context = %ctx,
        event_id = %event.id(),
        broker = %publisher.config.broker_url,
        "Critical event publish failed"
    );
    // Alert on repeated failures via metrics
}

// Never block handler on publishing errors
// Handler always returns 200 OK (event delivery is best-effort)
```

### Prometheus Metrics for Event Publishing

Metrics are automatically recorded by `KafkaPublisher`:

```rust
// Query success rate
rate(kafka_events_published_total{topic="your-topic"}[5m])

// Query failure rate by type
rate(kafka_events_failed_total{topic="your-topic", error_type="broker_unreachable"}[5m])

// Query latency percentiles
histogram_quantile(0.99, kafka_publish_latency_ms{topic="your-topic"})

// Alert on high failure rate
(rate(kafka_events_failed_total[5m]) / rate(kafka_events_published_total[5m])) > 0.01
```

### Cold Start Impact

Event publishing adds minimal cold start overhead:

- **Kafka producer initialization**: ~100-200ms (happens once at startup)
- **Per-publish latency**: ~10-50ms typical (non-blocking, does not affect HTTP response)
- **Memory overhead**: ~5-10 MB for rdkafka producer

Optimization tips:
- Keep Kafka broker accessible with low latency (<50ms)
- Use SNI/TLS caching for broker connections
- Monitor cold start times in production (`container_runtime_duration_seconds` metric)

### Configuration for Publishing

When generating project, provide:

```
Enable Kafka event publishing? yes
Kafka broker URL: kafka.example.com:9092
Kafka topic name: my-service-events
CloudEvents event name: com.example.myservice.event.published
```

These configure:
- `broker_url`: Kafka broker address for publishing
- `topic`: Kafka topic where events are sent
- `event_name`: CloudEvents type field for your events
- `compression`: Snappy (default, adjustable)
- `linger_ms`: 5ms default (batch small messages)
- `timeout_ms`: 10s default (fail-fast on unreachable broker)

{% if feature_cron %}
## Scheduled Work (feature_cron)

The opt-in `feature_cron` flag adds a Knative PingSource for cron-triggered
work. It does not add a CronJobSource. CronJobSource was removed in Knative
Eventing v0.14, and PingSource is the supported successor.

- Prompts and defaults: `cron_schedule` (`0 * * * *`), `cron_timezone` (`UTC`),
  and `cron_payload` (`{"message":"scheduled tick"}`).
- Values live in `deploy/base/helmrelease.yaml` under
  `spec.values.pingsources.scheduled` with `contentType: application/json`.
- The chart uses the root sink `sink: "app"` for the `services.app` Knative
  Service. There is no target path and no custom event type.
- The event type is fixed at `dev.knative.sources.ping`. The handler in
  `src/handlers/events.rs` routes on that constant.
- PingSource does not expose a delivery, retry, or DLQ spec. A failed delivery
  is not retried, and ticks missed while the adapter is down are not replayed.
  The adapter and the Knative Service can both cold start, so handlers must be
  idempotent and must not assume exactly-once delivery.
- The adapter runs in `knative-eventing` as `pingsource-mt-adapter`.
- `scripts/dev/install-knative-eventing.sh` installs Eventing core and the
  PingSource CRD for local development only. It requires cluster-admin.
- The payload is committed Git/HelmRelease configuration. Do not put secrets in
  it.
- Full guide: `docs/SCHEDULED_WORK.md`.

{% endif %}
## CloudEvents Crates (git dependency)

`axum-cloudevents` and `axum-cloudevents-macros` are **not vendored** in this
template. They live in
[`enchantednatures/axum-cloudevents`](https://github.com/enchantednatures/axum-cloudevents)
and are consumed as a public git dependency.

- Template dependency:
  `axum-cloudevents = { git = "https://github.com/enchantednatures/axum-cloudevents", tag = "v0.1.2" }`
- The macros crate is a path dependency inside the crate repository, so Cargo
  resolves both crates from the same checkout.
- No registry, index, token, `.cargo/config.toml`, `KELLNR_TOKEN` secret, or
  BuildKit secret is required. Generated projects and CI need only HTTPS access
  to GitHub.
- Update by changing the tag in `Cargo.toml.liquid` (or use `rev = "<sha>"`).
- The crate repository still has a `crates-v*` publish workflow for registry
  releases; git-consumption tags use `v*` and do not publish.
- Do **not** add a `crates/` directory back to this template or restore
  `COPY crates` in the Dockerfile. Changes to the crate source belong in the
  crate repository.

Full guide: `docs/CRATES.md`.

## Knative-Specific Constraints

- **Port 8080**: Always use port 8080 (required by Knative)
- **Health checks**: Implement `/health/live` (liveness) and `/health/ready` (readiness)
- **Graceful shutdown**: Handle SIGTERM for zero-downtime deployments
- **Fast startup**: Optimize cold start time (<2 seconds preferred)
- **B3 propagation**: Use B3 headers for distributed tracing (via opentelemetry-zipkin)

## Local Development Image Override

When working with the local development environment, images are built and pushed to a local Docker registry running at `localhost:5001`.

### Image Tagging Convention

- **Development builds**: Use `dev` tag (e.g., `localhost:5001/my-service:dev`)
- **Production builds**: Use `latest` or semantic version tags (e.g., `ghcr.io/org/my-service:1.0.0`)

### HelmRelease Image Override Pattern

The dev overlay automatically overrides the GHCR image reference with the local registry by patching the base HelmRelease:

```yaml
# deploy/overlays/dev/kustomization.yaml (excerpt)
patches:
  - target:
      kind: HelmRelease
      name: my-service
    patch: |-
      spec:
        values:
          services:
            app:
              nameOverride: ""
              image:
                repository: "kind-registry-dev:5000/my-service" # Local registry (in-cluster name)
                tag: "dev"                                       # Development tag
```

This allows:
- Base HelmRelease references the production registry (GHCR)
- Dev overlay automatically uses the local registry (no GHCR auth needed)
- Staging/prod overlays keep production images unchanged
- `make dev-restart` rebuilds and deploys with the local image

### Build Process

The `scripts/dev/build-and-deploy.sh` script:
1. Builds Docker image: `docker build -t localhost:5001/my-service:dev .` (host view of the Kind registry)
2. Pushes to local registry: `docker push localhost:5001/my-service:dev`
3. Renders the dev overlay: `kubectl kustomize deploy/overlays/dev`
4. Extracts the patched HelmRelease values and renders the local chart: `helm template <service> deploy/chart -f <values>`
5. Applies the rendered Knative Service → Knative pulls from the local registry (`kind-registry-dev:5000` in-cluster / `localhost:5001` on the host)

**No imagePullSecrets needed** for local development!

## Deployment Structure

The template uses a FluxCD HelmRelease that renders a local Helm chart (wrapping the `ksvc` chart dependency), plus optional Kustomize Components and imperative local-dev tooling:

### Directory Structure

```
deploy/
├── base/                        # Core application manifest (Flux HelmRelease)
│   ├── helmrelease.yaml         # HelmRelease → renders deploy/chart (app + optional postgres/kafka values)
│   ├── kustomization.yaml
│   ├── secret.yaml.example
│   └── object-storage-secret.yaml.example
├── chart/                       # Local Helm chart wrapping the ksvc chart dependency
│   ├── Chart.yaml               # ksvc 1.2.1 (oci://ghcr.io/enchantednatures/charts)
│   └── templates/common.yaml
├── components/                  # Optional Kustomize Components
│   └── flagger/                 # Custom metric MetricTemplate only (Canary is chart-rendered)
│       ├── kustomization.yaml
│       └── metric-templates.yaml
├── dev/                         # Local dev infrastructure (installed imperatively)
│   ├── app-overlay/             # Kind-only overlay: drops chart buckets, points ObjectStore at RustFS
│   ├── kind-config.yaml         # Kind cluster + local registry config
│   ├── infrastructure/          # redis, rustfs, kafka (Knative eventing sources)
│   └── observability/           # jaeger, otel-collector, prometheus
├── flux/                        # FluxCD Kustomizations (app + infra lifecycle)
│   ├── git-repository.yaml      # GitRepository source
│   ├── kustomization-dev.yaml   # App Kustomization → ./deploy/overlays/dev
│   ├── kustomization-staging.yaml
│   ├── kustomization-prod.yaml
│   ├── config/                  # Per-environment feature-flag wiring
│   │   ├── dev/kustomization.yaml
│   │   ├── staging/kustomization.yaml
│   │   └── prod/kustomization.yaml
│   ├── flagger-kustomization.yaml     # → deploy/infrastructure/flagger/operator
│   ├── cnpg-operator-kustomization.yaml  # → deploy/infrastructure/cnpg-operator
│   ├── gha-runner-kustomization.yaml  # → deploy/infrastructure/gha-runner
│   ├── postgres-kustomization.yaml
│   ├── image-policy.yaml        # Opt-in via enable_image_updates
│   ├── image-repository.yaml
│   └── image-update-automation.yaml
├── infrastructure/              # Cluster-wide operators (Flux-managed)
│   ├── flagger/operator/        # namespace + helmrepository + helmrelease
│   ├── cnpg-operator/           # CNPG operator + Barman plugin (remote manifests)
│   └── gha-runner/              # oci-repository + helmrelease
└── overlays/                    # Environment-specific HelmRelease patches
    ├── dev/kustomization.yaml      # base + dev values patch
    ├── staging/kustomization.yaml  # base + flagger component + staging values patch
    └── prod/kustomization.yaml     # base + flagger component + prod values patch
```

### Component-Based Architecture

**Key Benefits:**
- **Modular**: Features are opt-in via Kustomize Components and feature-flagged Flux Kustomizations
- **Cluster-wide operators**: The CNPG operator (+ Barman plugin) is installed once per cluster via Flux (gated by `feature_postgres`), mirroring the Flagger operator pattern
- **GitOps-ready**: Overlays are referenced by FluxCD Kustomizations; feature wiring lives in `deploy/flux/config/{env}/`
- **Single source of app config**: PostgreSQL/Kafka runtime settings flow through HelmRelease `spec.values` (patched per environment)

**Usage in Overlays:**

```yaml
# deploy/overlays/dev/kustomization.yaml (Local Development)
# No components — the CNPG operator is installed cluster-wide via Flux
# Postgres/Kafka values are patched into the base HelmRelease per environment

# deploy/overlays/staging/kustomization.yaml (Staging)
components:
  {% if feature_flagger %}
  - ../../components/flagger    # Canary + metric gates
  {% endif %}

# deploy/overlays/prod/kustomization.yaml (Production)
components:
  {% if feature_flagger %}
  - ../../components/flagger    # Canary + metric gates
  {% endif %}
  # NO operator component - operator installed cluster-wide via Flux
```

**Feature-flag wiring** happens in `deploy/flux/config/{dev,staging,prod}/kustomization.yaml`, which aggregates the app Kustomization (`deploy/flux/kustomization-{env}.yaml`) with the optional operator Kustomizations (flagger, cnpg-operator, gha-runner, postgres) and image-update resources, each gated by the corresponding feature flag.

**Local infrastructure** (Kind cluster, local registry, redis, rustfs, kafka, observability) is NOT part of the overlays — it lives in `deploy/dev/` and is installed imperatively by `scripts/dev/*` and Makefile targets (`make local-up`, etc.).

### CNPG Operator Installation

**Critical**: The CloudNativePG operator is installed **cluster-wide** via FluxCD (mirroring the Flagger operator pattern), not per-application.

- **All environments (`dev`/`staging`/`prod`)**: `deploy/flux/cnpg-operator-kustomization.yaml` (Flux Kustomization `cnpg-operator` in `flux-system`) renders `deploy/infrastructure/cnpg-operator/` — the CNPG operator 1.28.0 + Barman cloud plugin v0.11.0 remote manifests, installed into the `cnpg-system` namespace. The plugin manifest line is conditionally included: answering `yes` to the `barman_plugin_installed` prompt omits it (operator still installed; an existing plugin in `cnpg-system` is then a user prerequisite). It is included from `deploy/flux/config/{env}/kustomization.yaml`, gated by the `feature_postgres` flag.
- **Ordering**: `deploy/flux/postgres-kustomization.yaml` declares `dependsOn: [{name: cnpg-operator}]` so CNPG CRDs exist before Cluster/ScheduledBackup objects are applied. PostgreSQL itself is configured through the HelmRelease values (`spec.values.postgres`) patched per environment.

This prevents:
- Multiple operator installations (one per namespace)
- Version conflicts between applications
- Unnecessary resource duplication
- Deployment failures when operator CRDs are missing

### Object Bucket Provisioning (Ceph RGW / ObjectBucketClaim)

When `feature_postgres` and/or `feature_s3` is on, the app HelmRelease declares
`spec.values.objectBuckets`; the ksvc chart turns each entry into an
ObjectBucketClaim. A cluster bucket provisioner (Rook/Ceph RGW, a documented
cluster prerequisite) creates the bucket and publishes a claim-named Secret
(credentials) and ConfigMap (connection identity) in the release namespace.

Generate-time prompts:

- `ceph_bucket_storage_class` (default `ceph-bucket`) - StorageClass for both
  claims; it must use `reclaimPolicy: Retain` so pruning never destroys backups.
- `ceph_rgw_endpoint_dev` / `ceph_rgw_endpoint_staging` / `ceph_rgw_endpoint_prod`
  - the RGW endpoint the CNPG `ObjectStore` targets per environment. The app
  derives its own endpoint from the claim ConfigMap instead.

Per-environment bucket names (immutable once an ObjectBucketClaim first binds):

| Claim | dev | staging | prod |
| --- | --- | --- | --- |
| Postgres backups | `<project>-postgres-backups` | `<project>-postgres-backups-staging` | `<project>-postgres-backups-prod` |
| App data | `<project>-app-data` | `<project>-app-data-staging` | `<project>-app-data-prod` |

Consumption contracts:

- **Postgres backups**: the CNPG `ObjectStore`
  (`deploy/components/postgres/postgres-backup.yaml`) reads
  `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` from the claim Secret
  `<project>-postgres-backups`; per-env overlays patch `endpointURL` and
  `destinationPath` (`s3://<project>-postgres-backups[-env]/`).
- **App storage**: the base HelmRelease binds the claim with
  `services.app.objectBuckets.app-data` (`mode: envFrom`), so the chart injects
  the claim Secret `<project>-app-data` (`AWS_ACCESS_KEY_ID` /
  `AWS_SECRET_ACCESS_KEY`) and ConfigMap (`BUCKET_HOST` / `BUCKET_PORT` /
  `BUCKET_NAME`) as envFrom. The app-specific env entries stay
  `APP__S3__ENDPOINT=http://$(BUCKET_HOST):$(BUCKET_PORT)`,
  `APP__S3__BUCKET=$(BUCKET_NAME)`, and `APP__S3__REGION=us-east-1`; kubelet
  expands `$(VAR)` against envFrom entries before container env values, so no
  manual claim refs or ordering are needed. `<project>-secrets` keeps only
  `redis-url`.

Local Kind has no bucket provisioner: `deploy/dev/app-overlay` drops the chart
claims, removes the app objectBuckets binding, and sets `services.app.envFrom`
to the claim-named RustFS Secret/ConfigMap, whose init Job creates those
objects; the app-specific env entries still expand the `$(BUCKET_*)` keys. It
also points the `ObjectStore` back at the in-cluster RustFS. External-S3 and TLS
setups remove the binding and patch the app env entries per environment instead
(see `docs/STORAGE.md`).

## Configuration

- Use `figment` for hierarchical config (TOML files + env vars)
- Environment variables override TOML config
- Prefix env vars with `APP__` (e.g., `APP__REDIS__URL`)
- Never commit secrets; use Kubernetes secrets

## Generation Inputs Snapshot

Every generated project records its prompt answers in `.cargo-generate/values.toml`
(written by `post-generate.rhai`), and every service records its own in
`services/<slug>/.cargo-generate/values.toml` (written by `scripts/add-service.sh`).
`make template-update` re-renders the template with those values and three-way
merges the result (base = the recorded release, `v<version>`).

Invariants — CI (`scripts/check-template-values.sh`) enforces all of them:

1. The `TEMPLATE_VALUES_PLACEHOLDERS` list in `post-generate.rhai` must match
   every placeholder in `cargo-generate.toml` (names, order, no duplicates). Add
   or rename a placeholder, then run `scripts/check-template-values.sh --fix`.
2. `TEMPLATE_VALUES_VERSION` (`post-generate.rhai`) must equal
   `[template] version` (`cargo-generate.toml`), which must equal
   `[template] version` in `service-template/cargo-generate.toml`. Bump all three
   together and tag `v<version>`.
3. `.cargo-generate/.gitkeep` must exist: it creates the directory the Rhai hook
   writes into (Rhai's `file` module cannot create directories); the hook deletes
   it afterwards.
4. Only placeholders that `variable::is_set` reports are written, so conditional
   prompts need no matching condition in the hook. Do not hand-add conditions.
5. `[template] name` (cargo-generate's `project-name` built-in, i.e. `--name`) must
   stay in the snapshot: it decides `crate_name` and is independent of the
   `project_name` answer. Re-rendering with the wrong name silently renames the crate.
6. Never add a prompt whose answer is a secret — the snapshot is committed; nor
   rename/remove a placeholder without running the drift guard.

`scripts/test-template-values.sh` is the end-to-end test (generation, byte-identical
round trip, `add-service` snapshot, simulated release, merge/conflict/no-op paths).

## Commit Message Format

Follow Conventional Commits:
```
<type>(<scope>): <subject>

Types: feat, fix, docs, style, refactor, test, chore
Examples:
  feat(api): add user endpoint
  fix(storage): resolve S3 timeout
  docs(readme): update deployment instructions
```

## PgBouncer Pooler

When `postgres_pooler` is enabled (default `true` when `feature_postgres` is on),
the template adds a connection pooler sibling Kustomize Component
(`deploy/components/postgres-pooler/`) next to the postgres component.

- Pooler CR: `<project>-postgres-rw-pooler` (thin: `containers: []` override NOT
  customized — operator defaults own the pgbouncer pod).
- Type `rw`, `poolMode: transaction`, `client_tls_sslmode: require`,
  `auth_type: scram-sha-256`, `max_prepared_statements: 200` (sqlx prepared
  statements through pooled sessions), `default_pool_size: 20`.
- Automated integration (no authQuery/authQuerySecret/serverTLSSecret set):
  the operator wires `cnpg_pooler_pgbouncer` + `<cluster>-pooler` TLS auth
  itself. DO NOT set the deprecated `authQuerySecret`; it is deprecated.
- Routing: app DSN via APP__POSTGRES__HOST (postgres.host override in Rust).
- SANs: the pooler service name is registered in the Cluster's
  `spec.certificates.serverAltDNSNames` so the pooler's reused
  `<cluster>-server` certificate passes `verify-full`. Without this entry the
  app's TLS handshake fails with `UnknownIssuer`/hostname-mismatch symptoms.
- App pool sizing: `max_connections` stays per-pod (5); `default_pool_size`
  should cover `pooler_instances * max_scale * max_connections`.

Per-env instance numbers are patched by overlays (1/2/4), and the CR is
entirely absent when the prompt answers `false`.

## Active Technologies
- Rust 1.92+ (existing template), YAML manifests for Kubernetes resources + CloudNativePG Operator 1.28.0 (Kubernetes CRDs), Barman Cloud Plugin (barman-cloud.cloudnative-pg.io), FluxCD for GitOps deploymen (001-cloudnative-postgres-backups)
- PostgreSQL (deployed via CloudNativePG operator), S3-compatible object storage backed by chart-provisioned ObjectBucketClaims (Ceph RGW in dev/staging/prod, RustFS for local Kind) (001-cloudnative-postgres-backups)
- Flagger >=1.41.0 (optional, `flagger` feature flag — 1.41 introduced the Knative provider), k6-loadtester (grafana/flagger-k6-webhook chart 1.5.9), Knative provider (no service mesh)
- GitHub Actions Runner Controller (ARC) gha-runner-scale-set >=0.15.1 (optional, `feature_gha_runner` flag), Docker-in-Docker sidecar, scale-to-zero

## Flagger Canary Release Promotion

When `feature_flagger` is selected during `cargo generate`, the template adds automated canary release promotion via [Flagger](https://flagger.app).

### Architecture

```
FluxCD GitRepository
  └── FluxCD Kustomization (flagger)
        └── deploy/infrastructure/flagger/operator/
              ├── namespace.yaml           # flagger-system namespace
              ├── helmrepository.yaml      # flagger.app + grafana k6 webhook Helm repos
              └── helmrelease.yaml         # Flagger operator + k6-loadtester

FluxCD Kustomization (app) dependsOn (flagger)
  ├── deploy/base/helmrelease.yaml
  │     ├── flagger.loadTester.*          # k6 load-tester URL
  │     └── services.app.flagger.*        # chart-rendered Canary values
  └── deploy/overlays/{dev,staging,prod}/kustomization.yaml
        └── ../../components/flagger/      # Kustomize Component
              └── metric-templates.yaml    # Custom metric MetricTemplate (address patched per env)
```

The ksvc chart renders the `Canary` itself (builtin success-rate/p99 gates +
k6 webhooks); a HelmRelease postRenderer appends the custom metric gate that
references the `custom-metric` MetricTemplate and rewrites both k6 webhook
scripts to target `<service>.<target_namespace>.svc.cluster.local` instead of
the chart default `<service>-canary` host (which does not exist for the
Knative provider).

### How It Works

1. **Developer pushes** a new image tag; Flux ImageUpdateAutomation updates `deploy/base/helmrelease.yaml` (via the `{"$imagepolicy": ...}` marker)
2. **Flux reconciles** the HelmRelease — renders the ksvc chart with the new image tag, creating a new Knative revision
3. **Flagger detects** the new revision and starts canary analysis
4. **Traffic shifts** 10% → 20% → ... → 50% in 1-minute steps
5. **Metric gates** evaluated each step:
   - HTTP success rate ≥ `canary_success_rate_threshold`% (default 99%)
   - p99 latency ≤ `canary_latency_threshold_ms`ms (default 500ms)
   - Custom app metric ≥ 0 (placeholder — fill in with your business KPI)
6. **Promotion**: after 5 passing steps at maxWeight (50%), Flagger shifts 100% to the new revision
7. **Rollback**: if any metric gate fails `threshold` (5) consecutive times, Flagger rolls back to the primary revision and fires an alert

### Template Variables

| Variable | Default | Description |
|---|---|---|
| `canary_success_rate_threshold` | `99` | Min HTTP success rate % |
| `canary_latency_threshold_ms` | `500` | Max p99 latency in ms |
| `flagger_prometheus_url_staging` | dev observability URL | Prometheus queried by staging custom metric gate |
| `flagger_prometheus_url_prod` | dev observability URL | Prometheus queried by prod custom metric gate |
| `flagger_operator_metrics_server` | dev observability URL | Prometheus for the Flagger operator's built-in checks |
| `flagger_load_tester_namespace` | `flagger-system` | `flagger.loadTester.namespace` |
| `flagger_load_tester_service_name` | `k6-loadtester` | `flagger.loadTester.serviceName` |
| `flagger_load_tester_scheme` | `http` | `flagger.loadTester.scheme` (`http`/`https`) |
| `flagger_load_tester_port` | `80` | `flagger.loadTester.port` |
| `flagger_load_tester_path` | `/launch-test` | `flagger.loadTester.path` |
| `flagger_load_test_smoke_path` | `/health/live` | `services.app.flagger.loadTest.smokePath` |
| `flagger_load_test_path` | `/` | `services.app.flagger.loadTest.path` |
| `flagger_load_test_smoke_timeout` | `1m` | `services.app.flagger.loadTest.smokeTimeout` |
| `flagger_load_test_timeout` | `5m` | `services.app.flagger.loadTest.timeout` |

> **Prometheus is a hard requirement** for any cluster running canaries: without a
> reachable Prometheus, every gate fails and rollouts halt after 5 consecutive
> failures (automatic rollback). The defaults point at the dev-only observability
> stack — staging/prod clusters must set their own URLs. See `docs/FLAGGER.md`
> "Prerequisites".

### Operator Installation

Flagger is cluster-wide — install once via `deploy/flux/flagger-kustomization.yaml`.
The app FluxCD Kustomization should declare `dependsOn: [{name: flagger}]` to ensure
CRDs exist before Canary objects are applied. The Kustomization installs the
Flagger operator plus the `k6-loadtester` HelmRelease (chart `k6-loadtester` from
`https://grafana.github.io/flagger-k6-webhook`, image
`ghcr.io/grafana/flagger-k6-webhook:v0.5.9`, Service port 80 -> container 8000)
so the generated `/launch-test` k6 webhooks work. The stock flagger.app
`flagger-loadtester` is not installed (it has hey/wrk/ghz, no k6 or
`/launch-test`).

**Do NOT install Flagger per-application namespace** — it will conflict with an existing
cluster-wide installation.

### Monitoring Canary Progress

```bash
# Watch canary status in real time
kubectl describe canary <service-name> -n <namespace>

# Check Flagger logs
kubectl logs -n flagger-system deploy/flagger -f

# Check load tester
kubectl logs -n flagger-system deploy/k6-loadtester -f

# Manually pause a canary (halts traffic shifting until resumed)
kubectl annotate canary/<service-name> flagger.app/canary.paused="true" -n <namespace>

# Resume a paused canary
kubectl annotate canary/<service-name> flagger.app/canary.paused- -n <namespace>
```

### Customizing Metric Gates

Edit `deploy/overlays/{staging,prod}/kustomization.yaml` to change the custom-gate
Prometheus address per environment (JSON6902 patch on `kind: MetricTemplate`; defaults
come from the `flagger_prometheus_url_{staging,prod}` generate-time variables). The
builtin success-rate/p99 gates query the operator's `metricsServer` instead
(`flagger_operator_metrics_server`, data source: scraped Kourier gateway Envoy stats).

Edit `deploy/components/flagger/metric-templates.yaml` to:
- Update the custom metric PromQL query with your business KPI
- Add additional MetricTemplates for extra gates

Edit `deploy/base/helmrelease.yaml` to:
- Adjust `services.app.flagger.analysis.{stepWeight,maxWeight,interval,threshold}`
- Adjust `services.app.flagger.metrics.{successRateThreshold,latencyP99ThresholdMs}`
- Adjust `services.app.flagger.loadTest.{smokePath,path,smokeTimeout,timeout}`
- Adjust `flagger.loadTester.{namespace,serviceName,scheme,port,path}`
- Configure notification webhooks via a Canary postRenderer patch

Edit `deploy/components/flagger/metric-templates.yaml` to update the custom
metric PromQL query with your business KPI, and adjust the matching Canary
postRenderer gate in `deploy/base/helmrelease.yaml`.

### File Structure

```
deploy/
├── components/flagger/
│   ├── kustomization.yaml       # Kustomize Component (custom MetricTemplate only)
│   └── metric-templates.yaml    # Custom app metric gate (MetricTemplate)
├── infrastructure/flagger/
│   └── operator/
│       ├── kustomization.yaml   # References namespace + helmrepository + helmrelease
│       ├── namespace.yaml       # flagger-system namespace
│       ├── helmrepository.yaml  # flagger.app + flagger-k6-webhook Helm chart repositories
│       └── helmrelease.yaml     # Flagger + k6-loadtester HelmReleases
└── flux/
    └── flagger-kustomization.yaml  # FluxCD Kustomization for the operator
```

## GitHub Actions Self-Hosted Runner (ARC Scale Set)

When `feature_gha_runner` is selected during `cargo generate`, the template adds a per-repo self-hosted runner via [ARC (Actions Runner Controller)](https://github.com/actions/actions-runner-controller) `gha-runner-scale-set` Helm chart.

### Architecture

```
FluxCD GitRepository
  └── FluxCD Kustomization (runner) dependsOn (actions-runner-controller)
        └── deploy/infrastructure/gha-runner/
              ├── oci-repository.yaml   # OCI source for ARC scale set chart
              └── helmrelease.yaml      # Runner scale set HelmRelease
```

### How It Works

1. ARC controller (cluster-wide, pre-installed) watches for `AutoScalingRunnerSet` CRDs
2. The HelmRelease creates an `AutoScalingRunnerSet` bound to `githubConfigUrl` (this repo)
3. ARC listener monitors GitHub for `workflow_job` events targeting this runner label
4. On workflow trigger: ARC scales from 0 → N runner pods (up to `maxRunners`)
5. Each runner pod includes a Docker-in-Docker sidecar for container builds
6. After job completion: pods terminate, scale back to 0

### Prerequisites

The ARC controller operator must be installed cluster-wide **before** deploying the runner scale set. The Flux Kustomization declares `dependsOn: [{name: actions-runner-controller}]`.

A `github-auth-secret` Kubernetes Secret must exist in `actions-runner-system` namespace with a GitHub App or PAT for runner registration.

### Runner Pod Requirements

- The chart creates the runner's `<name>-gha-rs-kube-mode` ServiceAccount, Role,
  and RoleBinding. Do **not** set `template.spec.serviceAccountName`; a custom
  name without matching RBAC produces `serviceaccount ... not found` and the
  scale set cannot create runner pods.
- The Kubernetes-mode work volume is a PVC. Set
  `template.spec.securityContext.fsGroup: 1001` and
  `fsGroupChangePolicy: OnRootMismatch`; otherwise the runner cannot create
  `/home/runner/_work/_tool` and every job fails before its first step.
- Pin both the runner and dind images. `:latest` violates the
  `disallow-latest-tag` Kyverno policy used in some clusters.

### Template Variables

| Variable | Default | Description |
|---|---|---|
| `gha_runner_chart_version` | `0.15.1` | ARC runner scale set chart version |
| `gha_runner_image_tag` | `2.338.2` | GitHub Actions runner image tag |
| `gha_runner_max` | `4` | Maximum concurrent runners |
| `gha_runner_storage_class` | `openebs-hostpath` | StorageClass for work volume |
| `gha_runner_priority_class` | `actions-runner-high-priority` | PriorityClass for runner pods |
| `gha_runner_storage_size` | `50Gi` | Work volume size |

### Resource Defaults

| Container | CPU Request | CPU Limit | Memory Request | Memory Limit |
|---|---|---|---|---|
| runner | 2 | 2 | 8Gi | 8Gi |
| dind | 2 | 2 | 8Gi | 8Gi |
| listener | 100m | 100m | 128Mi | 128Mi |

### Using in CI Workflows

Reference the runner in `.github/workflows/*.yaml`:

```yaml
jobs:
  build:
    runs-on: <project-name>-runner
```

The `runnerScaleSetName` is set to `<project-name>-runner`, matching the HelmRelease name.

### File Structure

```
deploy/
├── infrastructure/gha-runner/
│   ├── kustomization.yaml     # References oci-repository + helmrelease
│   ├── oci-repository.yaml    # OCI source for ARC chart from ghcr.io
│   └── helmrelease.yaml       # Runner scale set with DinD sidecar
└── flux/
    └── gha-runner-kustomization.yaml  # FluxCD Kustomization, dependsOn ARC controller
```

## OpenCode AI Workflows (feature_opencode_ci)

When `feature_opencode_ci` is selected, generated projects get a GitHub Actions
workflow that runs the OpenCode CLI on the ARC self-hosted runner inside the
cluster. No Deployment, Service, ingress, or persistent OpenCode server is
needed: the runner pod is ephemeral and scales to zero.

### Architecture

```
GitHub event (workflow_dispatch / pull_request / /oc comment)
  -> Actions job on <project>-runner
  -> ARC runner pod in actions-runner-system
  -> install opencode + gh, expand a command template
  -> opencode run --standalone --auto --archived --model <model>
  -> review comment or branch + draft PR
```

### Templates and wrapper

- Commands live in `.opencode/commands/{review-pr,implement-feature,fix-issue}.md`.
- `.opencode/agents/reviewer.md` is read-only: shell is allowlisted to
  `gh pr view/diff/review`, `git diff/log/show`, and `rg`; edits, pushes,
  merges, and network fetches are denied.
- `opencode run` does **not** expand slash commands; `scripts/opencode-command.sh`
  strips frontmatter, substitutes `$ARGUMENTS`, and prints/runs the prompt.
- CI templates support `$ARGUMENTS` only. Do not use positional `$1` placeholders
  or `!` shell blocks in commands shipped to CI; the wrapper does not implement
  them. The TUI still supports them.
- `scripts/test-opencode-command.sh` covers substitution, fallback append,
  frontmatter metadata, unknown commands, and path traversal.
- `scripts/install-gh.sh` installs the GitHub CLI on the minimal ARC runner
  before any `gh` call.

### Workflow

- Source: `.github/workflows/opencode.yaml.liquid`; rendered as
  `.github/workflows/opencode.yaml`.
- `runs-on` follows `feature_gha_runner`: `<project>-runner` when enabled,
  otherwise `ubuntu-latest`.
- Jobs: manual review, manual implement/fix, automatic review, and `/oc`.
- Review jobs use only `GITHUB_TOKEN` (`contents: read`, PR/issue write) and
  cannot push. Write jobs and `/oc` use the `OPENCODE_GITHUB_TOKEN` fine-grained
  PAT and open draft PRs.
- Automatic review skips drafts, fork PRs, `opencode/*` branches, PRs labeled
  `no-ai-review`, and honors `OPENCODE_AUTO_REVIEW != 'false'`.
- `/oc` write runs are limited to owners/members/collaborators and same-repo PRs.
- AI comments carry `<!-- opencode -->` markers and AI branches start with
  `opencode/`, which prevents trigger loops.
- The default model is `opencode-go/deepseek-v4.1-flash`; `OPENCODE_MODEL`
  (repository variable) or the `model` dispatch input override it.

### Secrets

- `OPENCODE_API_KEY`: model provider key (OpenCode Go for the default).
- `OPENCODE_GITHUB_TOKEN`: fine-grained PAT with Contents/Pull requests/Issues
  read-write and Actions read. Add Workflows read-write only if the agent may
  edit `.github/workflows`.

### cargo-generate wiring

- The top-level `ignore` no longer drops all of `.opencode`; it ignores
  `.opencode/command` (speckit), `node_modules`, and package/lock files.
- `[conditional.'!feature_opencode_ci']` ignores the rendered workflow, the
  composite action, `.opencode/commands`, `.opencode/agents`, the wrapper, the
  GitHub CLI installer, its test, and `docs/OPENCODE_CI.md`.
- `.github/workflows/opencode-self.yaml` is the concrete self-hosted copy for
  this repository and is template-only. Keep it in sync with
  `opencode.yaml.liquid`.
- The template CI asserts the rendered runner label, triggers, model, files, and
  absence when the feature is off.

## Recent Changes
- bucket-notifications-ksvc-2.7: Bumped the pinned `ksvc` chart to 2.7.0
  (`deploy/chart/Chart.yaml` + `Chart.lock`). Generated values now use
  `objectBuckets.<bucket>.notifications.events.<event>` with required
  `sink: app`, native `prefix`/`suffix`, `partitions`, `consumers`, delivery,
  and per-event DLQ settings; shared auth/TLS defaults (`mechanism`,
  `userSecretRef`, `passwordSecretRef`, `useSSL`, `disableVerifySSL`) live under
  `notifications`. Removed the manual notification KafkaSource/Trigger wiring
  and the notification topic-partition postRenderer. Added prompts for managed
  Kafka SCRAM/TLS/topics.create/broker auth Secret/Redpanda superuser Secret and
  notification auth/TLS overrides. Docs cover the breaking sink/Eventing/Rook
  prerequisites and generated values checks cover native partitions, SCRAM/TLS,
  and `topics.create=false`. See issue #295.
- keda-kafka-autoscaling: Added opt-in `feature_keda` for Knative KafkaSource
  consumers using Knative Eventing's first-class `controller-autoscaler-keda`
  path (not the experimental `eventing-autoscaler-keda` controller). A KEDA
  HelmRelease (chart `2.21.2`) installs cluster-wide via
  `deploy/infrastructure/keda` + `deploy/flux/keda-kustomization.yaml`, sets
  `controller-autoscaler-keda: "enabled"` in the `knative-eventing`
  `config-kafka-features` ConfigMap, and Flux app Kustomizations depend on
  `keda`. Prompts `keda_min_scale` (default `1` to avoid cold-start
  consumer-group rebalancing), `keda_max_scale`, and `keda_lag_threshold`
  render onto `kafka.sources.<topic>.annotations` in the HelmRelease; the
  pinned `ksvc` chart moved `2.0.0` -> `2.6.0` for native per-source
  annotations. `scripts/dev/install-keda.sh`/`make dev-keda` cover Kind
  (also called by `make local-up`; `install-knative.sh` now installs the
  Knative Kafka controller for `event_source_kafka` and
  `install-knative-kafka.sh` honors `KUBECONFIG`). `docs/KEDA_AUTOSCALING.md`
  documents the rebalance caveat and tuning; CI adds the `keda-render` job and
  a `with-keda` E2E that scales on lag and back to min-scale after idle.
  Deployment workloads and `feature_keda=false` projects suppress all KEDA
  artifacts/annotations.
- objectbuckets-app-binding: Replaced the manual S3 claim Secret/ConfigMap env
  block with `services.app.objectBuckets.app-data` (`mode: envFrom`). The chart
  injects the claim Secret/ConfigMap as envFrom and the app keeps only
  `APP__S3__ENDPOINT=http://$(BUCKET_HOST):$(BUCKET_PORT)`,
  `APP__S3__BUCKET=$(BUCKET_NAME)`, and `APP__S3__REGION`. The dev overlay no
  longer duplicates the claim wiring; the Kind app-overlay drops the binding
  and supplies the RustFS claim-named objects through an explicit envFrom. CI
  renders assert the Secret/ConfigMap references and endpoint/key expansion.
- native-ksvc-service-account-name: Bumped the local chart dependency from
  `ksvc` 2.0.0 to 2.1.0 and deleted the `deploy/chart/templates/common.yaml`
  ServiceAccount shim (it now only invokes `ksvc.loader.generate`). HelmRelease
  values pass `services.<key>.serviceAccountName` directly; the service template
  sets it from `service_account` or the generated `<service>-sa` (removing the
  Flux post-renderer patches), and `ksvc` renders/validates it natively for
  Knative Services and Deployments. Tests/docs cover native values, absent
  post-renderers, unset defaults, and invalid/non-string rejection.
- ksvc-recreate-native: Bumped the pinned `ksvc` chart to 2.2.0 and removed the
  Recreate Deployment strategy HelmRelease post-renderer from both the root and
  service templates. `workload_strategy_type = "Recreate"` now renders natively
  with `workload.strategy.type: Recreate`; Knative + Recreate and Recreate +
  non-default `maxUnavailable`/`maxSurge` fail chart validation. Docs and CI
  render assertions cover the native strategy.
- route-latency-histograms: Shared `service_core::middleware::metrics_middleware`
  records `http_requests_total` and `http_request_duration_seconds` (explicit
  1ms–10s buckets) with a bounded `route` label from axum `MatchedPath`
  (templated routes like `/api/v1/items/{key}`; unmatched requests use
  `unmatched`, never raw paths), plus an `http_requests_in_flight` gauge
  decremented via RAII even on cancellation. Root, service, and dataflow
  routers use the shared middleware; direct `metrics` dependencies are gated
  to the handlers that need them. Docs (`MONITORING`, `API`,
  `GRAFANA_DASHBOARDS`, `FLAGGER`) and the Flagger `MetricTemplate` comments
  include per-route PromQL and app-histogram p99 examples, and the generated
  health test asserts exposition format, buckets, and route-label boundedness.
- chart-managed-flagger: `feature_flagger` now renders the Canary from the ksvc
  chart's `services.app.flagger` values instead of a standalone
  `deploy/components/flagger/canary.yaml`; prompts cover
  `flagger.loadTester.{namespace,serviceName,scheme,port,path}` and
  `services.app.flagger.loadTest.{smokePath,path,smokeTimeout,timeout}` plus
  the existing success-rate/p99 thresholds. A HelmRelease postRenderer appends
  the custom metric gate backed by the `custom-metric` MetricTemplate component
  (per-env Prometheus address patches preserved), and CI renders the chart to
  assert k6 webhook URLs, paths, timeouts, and metadata thresholds. The
  operator stack ships Grafana's `k6-loadtester` chart (port 80 -> 8000) so the
  defaults actually serve `/launch-test` with k6; the E2E uses the chart
  postRenderer/MetricTemplate gate once rather than appending a duplicate, and
  the thin service template uses the chart's new metric fields with `loadTest`
  disabled and no removed `prometheusAddress` patches.
- template-values-validation: `ci/template-values-full.toml` and
  `template-values.toml` now supply every active placeholder (including the
  conditional Kafka keys and template origin refs), and
  `scripts/check-template-values.sh` validates both presets against
  `cargo-generate.toml` (conditionals resolved, types/choices/regexes checked,
  unknown keys rejected, `--values <file>` for one file).
  `scripts/update-from-template.sh` names a missing no-default placeholder key
  concisely in its render error. Template version is `1.3.0`.
- service-account-rbac: Added opt-in service-scoped ServiceAccount/RBAC generation
  to the service template and `scripts/add-service.sh`
  (`--enable-service-account`, `--service-account-cluster-wide`,
  `--service-account-api-group`, `--service-account-resources`,
  `--service-account-verbs`). The generated `deploy/base/rbac.yaml` uses
  `<service>-sa` names; namespaced Role/RoleBinding by default, ClusterRole only
  when explicitly requested. The HelmRelease attaches the ServiceAccount to the
  chart-rendered workload with a Flux post-renderer (ksvc 2.2.0 also exposes a
  native `services.<key>.serviceAccountName` value). Per-environment overlays patch
  explicit `metadata.namespace` on namespaced RBAC objects so they keep their
  namespace without a global overlay transformer, and direct `cargo generate`
  invocation must enforce the same documented least-privilege validation as the
  wrapper. Choices are recorded in the service values snapshot, and the render
  tests cover opt-in/off, Knative, Deployment, cluster-wide, snake-case, and
  KafkaSource combinations. Template version is `1.3.0`.

- minimal-generation-profile: Added the `generation_profile` placeholder
  (`default` or `minimal`) and `template-values-minimal.toml` preset. Minimal
  projects omit Pact contract tests, Criterion benches, property tests and
  `src/handlers/validation.rs`, OpenAPI/Swagger (`utoipa`/`utoipa-swagger-ui`
  and annotations), and the demo `/hello` handler while retaining health,
  metrics, tracing, graceful shutdown, config, feature handlers, core tests, and
  deploy manifests. The default profile output is unchanged; CI renders a
  `minimal` matrix scenario and runs its generated tests.
- kyverno-scaling-guardrails: Added the opt-in `feature_kyverno_guardrails`
  prompt (default `false`). The HelmRelease sets `kyverno.enabled` and
  `kyverno.scaling.enabled`; `kyverno_scaling_api_version`
  (`policies.kyverno.io/v1` default, `v1beta1` for Kyverno 1.16) and
  `kyverno_scaling_enforcement` (`Deny` default, `Audit` alternative) control
  the chart-rendered `NamespacedValidatingPolicy` CRs for Knative autoscaling
  annotations, CNPG `instances`, and Dragonfly replicas/PDB. The CNPG policy is
  inert without `feature_postgres`; the Knative policy is inert for Deployment
  workloads. `scripts/dev/install-kyverno.sh` (Kyverno 1.20.0 by default) and
  `make dev-kyverno` install Kyverno into Kind, `make local-up` inserts the
  install step when the feature is on, and the `with-kyverno-guardrails` E2E
  asserts an invalid min/max range is denied while a valid one is admitted.
  `docs/KYVERNO_GUARDRAILS.md` covers the policies and the Audit vs Deny
  trade-off; the template render scenario `kyverno-guardrails` asserts the
  HelmRelease values and their absence when the feature is off.
- ksvc-recreate-native: Bumped the pinned `ksvc` chart to 2.2.0 and removed the
  Recreate Deployment strategy HelmRelease post-renderer from both the root and
  service templates. `workload_strategy_type = "Recreate"` now renders natively
  with `workload.strategy.type: Recreate`; Knative + Recreate and Recreate +
  non-default `maxUnavailable`/`maxSurge` fail chart validation. Docs and CI
  render assertions cover the native strategy.
- chart-service-account-name: Added the `services.<key>.serviceAccountName`
  value to the local wrapper chart (`deploy/chart/templates/common.yaml`). It
  injects `spec.template.spec.serviceAccountName` into the rendered Knative
  Service or Deployment workload, validates the value, and leaves the ksvc
  library output unchanged when unset. The chart does not create ServiceAccount
  or RBAC objects. Documented the value and its interaction with existing or
  generated ServiceAccounts across DEPLOYMENT, LONG_RUNNING_WORKLOADS, SECURITY,
  and SERVICE_TEMPLATE_CONTRACT, and added CI render assertions for both
  workload types plus invalid-name/falsy rejection and the unset default.
- manage-namespace-overlay-option: Added the `manage_namespace` generation
  prompt (default `true`). With `false`, `deploy/overlays/{dev,staging,prod}/namespace.yaml`
  is conditionally ignored and the overlay resource reference is dropped, so no
  `Namespace` resource or namespace metadata is applied; app resources keep their
  explicit `namespace: {{ target_namespace }}` declarations. Template version is `1.3.0`. CI adds a
  `namespace-management-render` job covering default/managed and unmanaged
  renders for all three overlays. See `docs/DEPLOYMENT.md`.
- cross-namespace-rbac-namespace: Root and service overlays no longer set a
  global Kustomize `namespace:` transformer; every app-scoped resource declares
  its namespace explicitly (components, Flagger Canary/MetricTemplate, Grafana
  dashboard, Strimzi metrics ConfigMap, service HelmRelease/Database), so
  cross-namespace RBAC added to an overlay stays in its own namespace (e.g.
  `flux-system`). `scripts/add-service.sh` falls back to the base HelmRelease
  namespace when an overlay has no `.namespace`, and
  `scripts/test-namespace-isolation.sh` (wired into CI) generates a
  non-default-namespace project and asserts RBAC/app namespace placement. This
  is breaking for existing projects using `make template-update`: user-added
  namespaced resources that relied on the removed transformer need explicit
  `metadata.namespace`; migration is documented in `docs/UPGRADING.md`,
  `CHANGELOG.md`, and generated overlay comments. CI Flagger/Postgres harnesses
  no longer inject a temporary `namespace:` transformer.- bucket-notification-review: Follow-up fixes from the #240 review. The
  generation-input hook writes `type = "array"` values (so
  `bucket_notification_events` survives `make template-update`), with an array
  round-trip in `scripts/test-template-values.sh`. The
  `bucket_notifications_received_total` labels are bounded: `event_type` maps
  only known S3 operations, and `topic` accepts only canonical
  `/apis/.../kafkasources/<name>#<topic>` sources; both fall back to `unknown`.
  The bucket-notification test fails under `REQUIRE_REDIS=1` instead of
  skipping and asserts the metric labels. Redpanda `monitoring` is gated on
  `feature_grafana_dashboards`, and `enable_consumer_group_metrics` is a YAML
  list. Unknown events are skipped and per-event Liquid state resets each
  iteration; key filters reject quotes/backslashes/newlines; topic names are no
  longer truncated. CI renders the Strimzi chart and exercises all six events
  with default topic naming. Template version is `1.2.1`.
- template-input-snapshot: Generated projects now record their prompt answers in
  `.cargo-generate/values.toml` (hook-written, committed) and every added service
  in `services/<slug>/.cargo-generate/values.toml`. `make template-update`
  (`scripts/update-from-template.sh`) re-renders the template at the recorded
  release (base) and the target ref (theirs) and three-way merges into the
  checkout — preview by default, `APPLY=1` to write, `NAME=<slug>` to scope to a
  service, `REF=<ref>` to pick a release. Snapshots also record `[template] name`
  (the `--name` input that decides `crate_name`, which is not `project_name`) and
  the template version, so re-renders keep the crate name and can advance the
  merge base. `scripts/check-template-values.sh` guards placeholder-list/version
  drift (root config, hook constant, service-template config) and
  `scripts/test-template-values.sh` covers generation, round-trip, service
  snapshots, merge/conflict/no-op paths.
- opencode-ci: Added the opt-in `feature_opencode_ci` prompt. Generated
  projects get an OpenCode workflow that runs on the ARC runner (or
  `ubuntu-latest` when `feature_gha_runner` is off) with `review-pr`,
  `implement-feature`, `fix-issue`, automatic PR review, and `/oc` comment
  triggers. `.opencode/commands/*` and `.opencode/agents/reviewer.md` are shared
  with the TUI; `scripts/opencode-command.sh` expands `$ARGUMENTS` because
  `opencode run` does not expand slash commands. Review jobs are read-only
  (`GITHUB_TOKEN`); write jobs use the `OPENCODE_GITHUB_TOKEN` fine-grained PAT
  and open draft PRs. The default model is `opencode-go/deepseek-v4.1-flash`.
  `.github/workflows/opencode.yml` was replaced by
  `.github/workflows/opencode-self.yaml` for this repository; generated
  projects get the rendered `opencode.yaml`. See `docs/OPENCODE_CI.md`.
- bucket-notification-queues: `feature_bucket_notifications` is now a
  multi-select event set (`put`, `post`, `copy`, `multipart`, `delete`,
  `delete-marker`). Each selected event gets its own `CephBucketTopic`,
  `CephBucketNotification`, Kafka `Topic`/`KafkaTopic`, `KafkaSource`,
  `Trigger`, and optional DLQ. Per-event prompts cover key prefix/suffix
  filters, partition counts (empty = `kafka.cluster.topics.partitions`), and
  DLQ enablement. `bucket_notification_topic_prefix` derives `<prefix>-<event>`
  topics. The HelmRelease postRenderer applies per-event partition counts to
  the chart-owned topic CRs until the chart exposes them natively. Broker autocreation is
  disabled and topics are chart-owned CRs. Strimzi enables its JMX metrics
  ConfigMap plus Kafka Exporter, and Redpanda enables `monitoring` plus
  consumer-group metrics, so the stock provider dashboards cover lag. The app
  metric now carries `event_type` and `topic`, and the app dashboard groups
  consumed notifications by queue. Array conditionals require
  `cargo-generate >= 0.23.14`.
- cloudevents-git-dependency: `axum-cloudevents` now resolves from the public
  `enchantednatures/axum-cloudevents` git repository at tag `v0.1.2` instead of
  the private Kellnr registry. The crate repository makes
  `axum-cloudevents-macros` a path dependency so the workspace resolves as a git
  dependency. Removed the `.cargo/config.toml` index, the `kellnr_index` prompt,
  the `KELLNR_TOKEN` guards/secrets, the Docker BuildKit `cargo_token` secret,
  `scripts/bootstrap-ci-secrets.sh`, and the `ci-secrets` Makefile targets.
  Bumped the template to `1.2.0`. Kellnr outages no longer block CI or Docker
  builds; only GitHub HTTPS access is required. See `docs/CRATES.md`.
- grafana-dashboards: Added the opt-in `feature_grafana_dashboards` prompt
  (default `false`). Enabled projects get
  `deploy/components/grafana-dashboards` (a `<project>-dashboard` ConfigMap
  labeled `grafana_dashboard: "1"` with a feature-gated dashboard JSON) included
  by all overlays. The dev observability stack gains
  `deploy/dev/observability/grafana.yaml` (Grafana 11.3.1 + `k8s-sidecar`
  1.27.4 watching `target_namespace`), and `make dev-forward` exposes Grafana on
  :3000. The app's metrics contract was tightened: `http_requests_total` now
  carries `status`, `http_request_duration_seconds` is a real histogram
  (explicit buckets in `crates/service-core`), and cron ticks record
  `scheduled_events_received_total`. `docs/GRAFANA_DASHBOARDS.md` documents the
  sidecar/operator/managed-Grafana paths. The component is intentionally
  template-side (app-specific panels and feature flags), not part of the `ksvc`
  chart.
- kellnr-published-crates (superseded by cloudevents-git-dependency): Moved
  `axum-cloudevents` and `axum-cloudevents-macros`
  out of the template into `enchantednatures/axum-cloudevents` (the old
  Copilot-generated 4-crate implementation is preserved on the
  `pre-vendored-import` tag and `legacy/copilot-implementation` branch), published
  both 0.1.0 to the private Kellnr registry, and switched `Cargo.toml.liquid` to
  the registry dependency. Generated projects get `.cargo/config.toml` (index
  only; `cargo login --registry kellnr` or `CARGO_REGISTRIES_KELLNR_TOKEN` for
  auth), CI uses `KELLNR_TOKEN`, and Docker builds pass the token as a BuildKit
  secret (`id=cargo_token`). Removed `crates/`, the `cloudevents-crates` CI job,
  and the Dockerfile `COPY crates`; added `docs/CRATES.md`. The crate repo
  publishes via `crates-v*` tags with `KELLNR_PUBLISH_TOKEN`.
- long-running-deployment: Added the `workload_type` prompt (`Knative` default, `Deployment` alternative). Deployment mode renders `services.app.workload.type: Deployment` with per-env replicas, rolling-update strategy, `terminationGracePeriodSeconds`, `preStopSleepSeconds`, a Service, and an optional PDB. A new `deploy/chart/templates/ingress.yaml` renders a standard `networking.k8s.io/v1` Ingress from `ingress.*` values (className, pass-through annotations, hosts/paths, TLS); `ingress_enabled` defaults to false. Knative-only artifacts (Flagger, KafkaSource/Trigger, PingSource, DomainMapping, managed Kafka, Kyverno exception) are ignored when Deployment is selected, and the prompts stay visible with “ignored for Deployment” labels. The app gains a `GET /api/v1/stream` SSE handler (`async-stream`, heartbeat metrics) generated only in Deployment mode; `make local-up`, `dev-logs`, `dev-status`, `dev-shell`, `dev-get-url`, `build-and-deploy.sh`, and `port-forward.sh` switch between `ksvc` and Deployment/Service commands. CI adds a `long-running` render scenario (with incompatible features forced on to prove suppression) and a Kind E2E that holds the SSE connection for 305s; the cluster smoke workflow supports Deployment via `SMOKE_SERVICE_URL` or a port-forward fallback. New `docs/LONG_RUNNING_WORKLOADS.md`; `docs/KNATIVE_CONSTRAINTS.md` documents the alternative and the chart’s rejection table.
- kafka-managed-provider: Added `kafka_managed_provider` (default `redpanda`, alternative `strimzi`) under `kafka_managed_cluster`. The HelmRelease sets `kafka.cluster.provider` and gates the Redpanda tuning block; `APP__KAFKA__BROKER_URL` is `<project>-kafka:9093` for Redpanda or `<project>-kafka-kafka-bootstrap:9092` for Strimzi. The Kyverno exception remains Redpanda-specific.
- bucket-notifications: Added the opt-in `feature_bucket_notifications` prompt (under managed Kafka, default `false`). When `feature_s3=true`, the app-data bucket declares `objectStore` (`ceph_object_store_name`/`ceph_object_store_namespace`) and a `put` notification; the chart renders `CephBucketTopic`/`CephBucketNotification` plus the `<project>-app-data-put` Kafka topic. The HelmRelease adds an `s3-events` KafkaSource (sinking to the Broker) and a Trigger filtered on the KafkaSource's CloudEvent `source` so the main topic is not delivered twice. The s3-events DLQ sets `env: []` to avoid Knative >= 1.23's `fieldRef` rejection. `src/handlers/events.rs` accepts the S3 `Records[]` payload when enabled. Requires Rook's notification CRDs and the managed Kafka cluster (plaintext/no-auth); `deploy/dev/app-overlay` removes the bucket claims and the s3-events source for Kind. The template now pins `ksvc` 1.2.1.
- managed-kafka: Added the opt-in `kafka_managed_cluster` prompt (only prompted when `event_source_kafka=true`, default `false`). Managed mode makes the app chart render a Redpanda `Redpanda` cluster + source `Topic`, a Knative Kafka `Broker` and `Trigger`, and a `KafkaSource` whose bootstrap is derived by the chart (`<project>-kafka.<namespace>.svc.cluster.local:9093`) and which sinks to the Broker. Neither the sources nor the broker config may set `bootstrapServers`/`sink` in that mode — the chart fails the render. The app gets `APP__KAFKA__BROKER_URL=<project>-kafka:9093`, the DLQ image is pinned to `v1.23.0`, and Redpanda tuning is disabled plus every generated container sized so a require-resources policy passes. `deploy/kyverno/policyexception.yaml` (Kyverno exception for the operator's privileged `tuning` init container) ships only in managed mode and must be applied in Kyverno's exception namespace (`kyverno-system`), not the app namespace. `deploy/dev/app-overlay` is the Kind fallback: it drops `kafka.cluster`/`kafka.broker`/`kafka.triggers` and restores the local Kafka StatefulSet bootstrap and `sink: app`. The external-Kafka path is unchanged when the flag is `false`; CI gates it in the `managed-kafka-render` job.
- v1.0.0-readiness: Tagged `v1.0.0`. Fixed the LICENSE/metadata mismatch (MIT), the Docker HEALTHCHECK (install `curl`; `wget` was absent), Flagger metric-template variables being eaten by Liquid (`{% raw %}`), a generated README documenting a nonexistent docker-compose flow, and `postgres_storage_class` being a dead prompt (now sets the CNPG Cluster `storage.storageClass`). Wired the orphaned `tests/integration/{kafka_publishing_test,postgres_integration_test}.rs` into `tests/integration.rs` (live-DB cases `#[ignore]`d) and added a CI job that runs them against Redis/RustFS/PostgreSQL; added 22 unit tests for the `axum-cloudevents` crates (which found two real bugs: the derive only accepted the `=` attribute form, and a missing `ce-id` fell through to JSON parsing). CI now runs `cargo fmt --check` and a release-profile build, pins every floating action ref, retargets the naming tests to the HelmRelease/chart on PR/push, and asserts template-internal files never leak. Deleted the stale local test surface (`scripts/test-template-matrix.sh`, `tests/e2e`, `validate-knative-service.sh`, …); E2E lives in `template-e2e-test.yaml`. Root `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, issue/PR templates added; `AGENTS.md` is excluded from generated projects.
{% if feature_cron %}
- feature-cron-scheduled-work: Added opt-in `feature_cron` scheduled work with a Knative PingSource (`pingsources.scheduled`, fixed type `dev.knative.sources.ping`, root `sink: "app"`), a `dev.knative.sources.ping` handler branch, and a local-dev Eventing install script. CronJobSource was removed in Knative Eventing v0.14, so the template does not use it. Deliveries are not retried and missed schedules are not replayed; see `docs/SCHEDULED_WORK.md`.
{% endif %}
- cluster-smoke: Added the opt-in `feature_cluster_smoke` prompt (with `smoke_environment`). Generated projects get `.github/workflows/smoke-deploy.yaml` — a post-merge verification job that never deploys (Flux stays the only deployer): it triggers on `workflow_run` of "CI/CD Pipeline" for `default_branch`, reconciles the `<project>-<env>` Kustomization, waits for the HelmRelease/Knative Service, and asserts the running image digest equals the `sha-<commit>` tag CI built, then checks `/health/*`, `/metrics`, the hello endpoint, Postgres upsert/read-back and S3 write/read/delete when those features are on. Credentials: `SMOKE_KUBECONFIG_B64` (missing = no-op) and optional `SMOKE_SERVICE_URL`; the RBAC needs only get/list/watch plus `patch` on Kustomizations/ImageUpdateAutomations (reconcile annotations). Ignore patterns match the **rendered** filename, not the `.liquid` source. The full-stack template CI renders the workflow and asserts runner label, environment, Kustomization name, `DIGEST_STRICT`, and no leaked liquid.
- zero-setup-deploy: Generated projects now carry the deploy surface behind optional prompts — SSH `git_auth_secret`, `image_pull_secret`, `custom_domain` (ClusterDomainClaim + DomainMapping), `network_policy_allow_all` — and all overlays follow `target_namespace` (namespace resource included) with matching Flux health checks. `make deploy <env>` commits + pushes + applies the Flux bootstrap (no-op after the first run), `make git-auth` creates the SSH deploy-key Secret via `scripts/bootstrap-git-auth.sh`, and the local Kind lifecycle is `make local-up`/`make local-down` (old names aliased). `.sops.yaml` moved to a gitignored `.sops.yaml.example`; template-only files (`ci/template-values-full.toml`, the dev-setup-validation workflow, `.omo`) no longer ship.
- marrakesh-backport: Ported the deployment fixes a real generated project surfaced. The HelmRelease now uses a named `services.app` key (with `nameOverride: ""`) and the Kafka source `sink` points at it; a postRenderer strips the `fieldRef` env list from the DLQ Knative Service (Knative >= 1.23 rejects it); per-env patches layer over the base instead of clobbering `sink`/`delivery`/`dlq` and the dev overlay keeps `APP__POSTGRES__HOST`; CNPG Cluster and Pooler pods carry resource requests/limits so `require-pod-resources` policies admit them; the Dockerfile builder and runtime both use trixie with the librdkafka build deps; telemetry honors `APP__TELEMETRY__OTLP_ENDPOINT`; the test harness installs one global metrics recorder and injects `ConnectInfo`; the generated CI/release workflows run on ARC runners and authenticate Trivy; `make bootstrap` renders each config with `--load-restrictor=LoadRestrictionsNone`; and the default PostgreSQL major is now 18.
- ksvc-ceph-bucket-adoption: App S3 and Postgres backups now consume chart-provisioned ObjectBucketClaims (Ceph RGW). Bucket names are `<project>-postgres-backups[-env]` and `<project>-app-data[-env]`; both read credentials from the claim-named provisioner Secret and bucket identity from its ConfigMap (app endpoint `http://$(BUCKET_HOST):$(BUCKET_PORT)`, env names unchanged). Local Kind falls back to RustFS via `deploy/dev/app-overlay` (the RustFS init Job mimics the provisioner contract); the dead staging/prod `s3-config` ConfigMaps were removed; external-S3/TLS setups patch the app env per environment.
- rustfs-dev-storage: Replaced the dev/CI MinIO deployment with RustFS (`rustfs/rustfs:1.0.1`) and the `mc` client with `rc` (`cargo install rustfs-cli`); dev namespace/service `rustfs`, credentials rustfsadmin/rustfsadmin, console :9001, endpoints updated in manifests, overlays, scripts and docs
- pgbouncer-pooler: Added opt-in PgBouncer via a sibling Pooler component (`deploy/components/postgres-pooler`, `postgres_pooler` prompt, per-env instances 1/2/4); Cluster registers the pooler service name in `spec.certificates.serverAltDNSNames` so `verify-full` works through the reused `<cluster>-server` cert; app routes through it via `APP__POSTGRES__HOST` (postgres.host override)
- shipped-cnpg-stack: Built the full shipped `feature_postgres` stack — `deploy/components/postgres` holds the CNPG Cluster (TLS enforced via pg_hba, SCRAM, plugin WAL archiver), barman-cloud ObjectStore and ScheduledBackup; per-env JSON6902 patches in overlays set instances (1/2/3) and retention (7/14/30d); per-env app Flux Kustomizations gained `dependsOn: cnpg-operator`, Cluster healthChecks and SOPS decryption (the dangling `deploy/flux/postgres-kustomization.yaml` was removed)
- shipped-postgres-runtime: sqlx 0.8.6 pool + embedded migrations run at startup (advisory locked); `PostgresConfig` (figment APP__POSTGRES__*), demo items upsert/get handlers, `AppError::Database`, DB SELECT 1 in `/health/ready` only, CA cert mounted at `/etc/secrets/pg-ca/ca.crt`, `APP__POSTGRES__URL` from the auto-generated `<cluster>-app` secret
- cnpg-operator-cluster-wide: Moved CNPG operator 1.28.0 + Barman plugin v0.11.0 from dev-only Kustomize Component (`deploy/components/operator`, deleted) to cluster-wide FluxCD install (`deploy/infrastructure/cnpg-operator` + `deploy/flux/cnpg-operator-kustomization.yaml`), wired into all env flux configs gated by `feature_postgres`
- 001-cloudnative-postgres-backups: Added Rust 1.92+ (existing template), YAML manifests for Kubernetes resources + CloudNativePG Operator 1.28.0 (Kubernetes CRDs), Barman Cloud Plugin (barman-cloud.cloudnative-pg.io), FluxCD for GitOps deploymen
- flagger-canary: Added opt-in Flagger canary release promotion with Knative provider, Prometheus metric gates (success rate + p99 latency + custom), and FluxCD HelmRelease operator lifecycle management
- gha-runner: Added opt-in per-repo GitHub Actions self-hosted runner (ARC gha-runner-scale-set) with Docker-in-Docker sidecar, scale-to-zero, and FluxCD lifecycle management
