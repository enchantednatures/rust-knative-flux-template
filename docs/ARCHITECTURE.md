# Architecture Guide

This document explains the system architecture, design decisions, and component interactions in {{ project_name }}.

## System Overview

```
┌─────────────────────────────────────────────────────────────────┐
│                     Client Requests                             │
└────────────────────────────┬────────────────────────────────────┘
                             │
                             ▼
┌─────────────────────────────────────────────────────────────────┐
│              Knative Service (Auto-scaling)                      │
│  - Min/Max replicas                                             │
│  - Automatic scale-to-zero                                      │
│  - Traffic splitting (canary/blue-green)                        │
└────────────────────────────┬────────────────────────────────────┘
                             │
                             ▼
┌─────────────────────────────────────────────────────────────────┐
│         Axum Web Framework + Tokio Runtime                       │
│  ┌──────────────────────────────────────────────────────────┐   │
│  │ HTTP Handlers                                            │   │
│  │  - Health checks (/health/*)                            │   │
│  │  - API endpoints (/api/*)                               │   │
│  {% if feature_s3 %}│  - Storage operations                              │   │
│  │  - Upload/Download/Delete                               │   │
│  {% endif %}│  - Metrics (/metrics)                                  │   │
│  └──────────────────────────────────────────────────────────┘   │
└────────────────────────────┬────────────────────────────────────┘
                             │
                    ┌────────┴────────┐
                    │                 │
                    ▼                 ▼
        ┌─────────────────────┐   ┌──────────────────┐
        │   AppState          │   │ OpenTelemetry    │
        {% if feature_redis %}│ ┌─────────────────┐ │   │ ┌──────────────┐ │
        │ │ Redis Client    │ │   │ │ Tracing      │ │
        │ └─────────────────┘ │   │ ├──────────────┤ │
        {% endif %}{% if feature_s3 %}│ ┌─────────────────┐ │   │ │ Metrics      │ │
        │ │ OpenDAL         │ │   │ ├──────────────┤ │
        │ │ S3 Operator     │ │   │ │ Structured   │ │
        │ └─────────────────┘ │   │ │ Logging      │ │
        {% endif %}└─────────────────────┘   └──────────────────┘
                    │                 │
        ┌───────────┘                 └──────────────┐
        │                                            │
        ▼                                            ▼
  {% if feature_redis %}┌──────────────┐                         ┌──────────────────┐
  │ Redis        │                         │ OpenTelemetry    │
  │ (Sessions/   │                         │ Collector        │
  │  Cache)      │                         │                  │
  └──────────────┘                         └────────┬─────────┘{% else %}                                            ┌──────────────────┐
                                            │ OpenTelemetry    │
                                            │ Collector        │
                                            └────────┬─────────┘{% endif %}
                                                   │
                                  ┌────────────────┼────────────────┐
                                  │                │                │
                                  ▼                ▼                ▼
                            ┌──────────┐    ┌──────────┐    ┌────────────┐
                            │ Jaeger   │    │Prometheus│    │ Log Store  │
                            │ (Traces) │    │(Metrics) │    │ (Loki/ELK) │
                            └──────────┘    └──────────┘    └────────────┘
{% if feature_s3 %}
        ┌─────────────────────┐
        │ OpenDAL S3 Backend  │
        └──────────┬──────────┘
                   │
        ┌──────────┴──────────┐
        │                     │
        ▼                     ▼
   ┌──────────┐          ┌──────────┐
   │ RustFS   │          │ AWS S3   │
   │ (Dev)    │          │ (Prod)   │
   └──────────┘          └──────────┘
{% endif %}
```

## Component Breakdown

### Axum Web Framework

The application is built on **Axum**, a fast, ergonomic web framework:
- Type-safe routing
- Extractors for dependency injection (path params, query strings, state)
- Tower middleware support
- Excellent error handling with custom responses

**Location**: `src/main.rs`, `src/routes.rs`, `src/handlers/`

### AppState

Central application state shared across all handlers:

```rust
pub struct AppState {
    {% if feature_redis %}pub redis: MultiplexedConnection,
    {% endif %}{% if feature_s3 %}pub storage: Operator,
    {% endif %}pub metrics_handle: PrometheusHandle,
}
```

This allows:
{% if feature_redis %}- Shared Redis connection pool
{% endif %}{% if feature_s3 %}- Shared S3/OpenDAL operator
{% endif %}- Dependency injection via `State` extractor
- Easy testing with mock state

**Location**: `src/state.rs`

### Configuration Management

Three-tier configuration hierarchy:
1. **Environment Variables** (highest priority): `APP__SERVER__PORT=8080`
2. **Environment-Specific File**: `config/{env}.toml` (e.g., `config/development.toml`)
3. **Default File** (lowest priority): `config/default.toml`

Configuration is loaded at startup and immutable during runtime.

**Location**: `src/config.rs`

### OpenTelemetry Integration

Comprehensive observability stack:

- **Tracing**: All requests generate distributed traces with context propagation
  - B3 Propagation for Knative compatibility
  - Custom spans for business logic
  - Automatic HTTP/{% if feature_redis %}Redis/{% endif %}dependency tracing

- **Metrics**: Prometheus-compatible metrics
  - HTTP request latency (histograms)
  - Request count (counters)
  - Custom application metrics

- **Logging**: Structured JSON logs with context
  - Correlation IDs from traces
  - Severity levels
  - Contextual fields

All telemetry flows to OpenTelemetry Collector, which routes to:
- **Jaeger** for distributed tracing
- **Prometheus** for metrics
- **Loki/ELK** for centralized logging

**Location**: `src/observability.rs`

{% if feature_s3 %}
### OpenDAL S3/RustFS Integration

**OpenDAL** provides a unified interface to multiple storage backends:

- **Abstraction Layer**: Same code works with RustFS (local), AWS S3, Google Cloud Storage, etc.
- **Built-in Retry Logic**: Automatic retries on transient failures
- **Connection Pooling**: Efficient HTTP connection management
- **Operation Types**:
  - `write()` - Upload/overwrite object
  - `read()` - Download object
  - `list()` - List objects with prefix
  - `stat()` - Get object metadata
  - `delete()` - Delete object
  - `rename()` - Move object

**Initialization Flow**:
1. Load S3 config (endpoint, bucket, credentials)
2. Build OpenDAL operator with S3 backend
3. Store in AppState for handler access
4. All storage operations go through the operator

**Testing**: RustFS for local development, AWS S3 for production

**Location**: `src/main.rs` (initialization), handlers use via `State(state).storage`

{% endif %}

### Request Lifecycle

```
1. Client Request
   │
   ▼
2. Knative Ingress (LoadBalancer/Ingress)
   │
   ▼
3. Axum Router
   │
   ├─ Extract path/query params
   ├─ Extract State (AppState)
   ├─ Initialize trace span
   │
   ▼
4. Handler Execution
   │
   ├─ Validate input
   {% if feature_redis or feature_s3 %}├─ Access {% if feature_redis %}Redis/{% endif %}{% if feature_s3 %}Storage{% endif %}
   {% endif %}
   ├─ Create trace spans
   │
   ▼
5. Response Generation
   │
   ├─ Serialize response
   ├─ Record metrics
   ├─ Emit trace spans
   │
   ▼
6. HTTP Response to Client
```

## Design Decisions

### Why Knative Serving?

- **Serverless**: Pay only for actual usage, automatic scale-to-zero
- **Auto-scaling**: Handles traffic spikes without pre-provisioning
- **Revision Management**: Easy canary deployments and traffic splitting
- **CloudEvents Support**: First-class support for event-driven architectures
- **Industry Standard**: Used by Google Cloud Run, IBM Cloud Functions, etc.

### Why FluxCD for GitOps?

- **Declarative**: Infrastructure as Code in Git
- **Automated**: Changes sync automatically to cluster
- **Auditable**: Full Git history of infrastructure changes
- **Multi-tenancy**: Separate namespaces per team/app
- **Image Automation**: Auto-update image references on new builds

### Why OpenDAL for Storage Abstraction?

- **Provider Agnostic**: Same code works with any S3-compatible service
- **Reduced Vendor Lock-in**: Easy migration from RustFS to AWS S3
- **Ergonomic API**: Rust futures-based, async/await friendly
- **Retry Policies**: Built-in retry logic with exponential backoff
- **Production Ready**: Used by Apache projects

{% if feature_redis %}
### Why Redis?

- **Fast**: In-memory, nanosecond latency
- **Versatile**: Caching, sessions, queues, pub/sub
- **Clustering**: High availability via Redis Cluster or Sentinel
- **Simple**: Easy setup and monitoring
{% endif %}

### Configuration Hierarchy

Environment variables override files because:
- **Flexibility**: Different configs per environment without rebuilding
- **Security**: Secrets (credentials) via env vars, never in code/files
- **Kubernetes Native**: ConfigMaps and Secrets map naturally to env vars

## Scaling Behavior

### Knative Auto-scaling

```
Traffic Detection
    │
    ├─ Measure: Requests per second, concurrency
    │
    ▼
Calculate Desired Replicas
    │
    ├─ Formula: current_concurrency / target_concurrency × current_replicas
    │
    ▼
Scale Pods
    │
    ├─ Min: 1 (or 0 for serverless)
    ├─ Max: Configured limit (e.g., 100)
    │
    ▼
Monitor and Adjust
```

**Configuration** (in `deploy/base/helmrelease.yaml`):
```yaml
services:
  "":
    scaling:
      minScale: 1
      maxScale: 10
      target: 100
```

### Startup Sequence

1. **Cold Start**: 
   - Knative creates pod from image
   - Application initializes (parse config{% if feature_redis %}, connect to Redis{% endif %}{% if feature_s3 %}, init S3{% endif %})
   - Health check passes (/health/ready)
   - Pod marked ready for traffic

2. **Warm Start**: 
   - Existing pod receives request
   - ~1-5ms response time (depending on operation)

3. **Scale-to-Zero**:
   - If no requests for 5+ minutes
   - Knative terminates pods
   - Next request triggers cold start
   - Graceful shutdown closes connections

## Dependencies

### External Services

| Service | Purpose | Criticality | Local Dev | Production |
|---------|---------|-------------|-----------|------------|
| Kubernetes | Container orchestration | REQUIRED | Kind (tests) | EKS/GKE/etc |
| Knative | Serverless runtime | REQUIRED | Included in Kind | Pre-installed |
{% if feature_redis %}| Redis | Caching/sessions | OPTIONAL | {% if env_local %}make local-up{% else %}self-hosted{% endif %} | AWS ElastiCache/Redis Enterprise |
{% endif %}| {% if feature_s3 %}RustFS/S3 | Object storage | REQUIRED | {% if env_local %}make local-up{% else %}self-hosted{% endif %} | AWS S3 |{% else %}OpenTelemetry | Observability | OPTIONAL | {% if env_local %}make local-up{% else %}self-hosted{% endif %} | Dedicated collector |{% endif %} |
{% if env_local %}
| OpenTelemetry | Observability | OPTIONAL | {% if env_local %}make local-up{% else %}self-hosted{% endif %} | Dedicated collector |
{% endif %}
{% if env_local %}
| Jaeger | Distributed tracing | OPTIONAL | {% if env_local %}make local-up{% else %}self-hosted{% endif %} | Cloud provider/self-hosted |
{% endif %}
{% if env_local %}
| Prometheus | Metrics collection | OPTIONAL | {% if env_local %}make local-up{% else %}self-hosted{% endif %} | Cloud provider/self-hosted |
{% endif %}

### Rust Dependencies

Key crates:
- **axum**: Web framework
- **tokio**: Async runtime
{% if feature_redis %}- **redis**: Redis client
{% endif %}{% if feature_s3 %}- **opendal**: Unified storage API{% endif %}
- **opentelemetry**: Telemetry SDK
- **tracing**: Structured logging
- **serde**: Serialization
- **serde_json**: JSON handling

See `Cargo.toml` for complete dependency tree.

## Data Flow Examples

### {% if feature_s3 %}S3 Upload Request{% else %}Health Check{% endif %}

{% if feature_s3 %}
```
Client: POST /api/upload
       └─ Content: {"key": "docs/report.pdf", "data": "base64..."}
                   │
                   ▼
        Axum Handler: upload_handler
               │
               ├─ Extract JSON body
               ├─ Decode base64 data
               │
               ▼
        AppState.storage.write("docs/report.pdf", bytes)
               │
               ├─ OpenDAL S3 backend
               │
               ▼
        RustFS/S3 HTTP API
               │
               ├─ PUT /docs/report.pdf
               │
               ▼
        Object stored in bucket
               │
               ▼
        HTTP 201 Created
               │
               ▼
        Jaeger: Trace span "upload_handler" with duration
        Prometheus: request_duration_seconds histogram
        Logs: Structured JSON with trace_id
```

### Distributed Trace Flow

```
1. Request arrives with B3 or W3C headers (trace_id, span_id)
2. `make_http_span` extracts the remote context and creates the `http.request` root span
3. `request_id_middleware` propagates `x-request-id` onto the request and response
4. Handler spans (`handler.*`) are created as children of `http.request`
5. External operations are wrapped with `.instrument()`: {% if feature_redis %}`redis.ping`, {% endif %}`db.*`, `s3.*`, `kafka.publish`
6. Spawned Kafka publishes are instrumented with a `kafka.publish_task` span created before `tokio::spawn`
7. All spans are collected and sent to the OpenTelemetry Collector
8. Collector forwards to Jaeger
9. Jaeger combines the application and Knative infrastructure spans into one trace
```

{% else %}
```
Client: GET /health/live
               │
               ▼
        Knative Service
        (Load Balancer)
               │
               ▼
        Axum Router
        matches: /health/live
               │
               ▼
        handlers::health::liveness
               │
               ├─ Return 200 OK (no dependencies)
               │
               ▼
        HTTP 200 OK
        (Always succeeds, even if {% if feature_redis %}Redis{% else %}a dependency{% endif %} is down)
```

### Health Check with Dependency Check

```
Client: GET /health/ready
               │
               ▼
        handlers::health::readiness
               │
               {% if feature_redis %}├─ Check Redis connection
               │  └─ PING command
               │     └─ If fails, return 503 unavailable
               │
               ▼
        HTTP 200 OK (if Redis healthy)
        HTTP 503 Service Unavailable (if Redis unhealthy){% else %}├─ No external dependency checks (stateless)
               │
               ▼
        HTTP 200 OK (always ready){% endif %}
               │
               ▼
        Knative uses for readiness probe
        - Only sends traffic to ready pods
        - Terminates pods if readiness fails
```

{% endif %}

## Error Handling Strategy

The application uses a custom `AppError` type for consistent error handling:

```rust
pub enum AppError {
    NotFound(String),
    BadRequest(String),
    InternalServerError(String),
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        let (status, body) = match self {
            AppError::NotFound(msg) => (StatusCode::NOT_FOUND, msg),
            AppError::BadRequest(msg) => (StatusCode::BAD_REQUEST, msg),
            AppError::InternalServerError(msg) => (StatusCode::INTERNAL_SERVER_ERROR, msg),
        };
        
        (status, Json(json!({"error": body}))).into_response()
    }
}
```

Benefits:
- Consistent error format
- Automatic HTTP status codes
- Logged with context
- Traced in distributed traces

## State Machine: Pod Lifecycle

```
┌──────────────────┐
│  Pod Created     │
│  (Cold Start)    │
└────────┬─────────┘
         │
         ▼
┌──────────────────┐
│ App Initializing │
│ - Parse config   │
{% if feature_redis %}│ - Connect Redis  │
{% endif %}
{% if feature_s3 %}│ - Init S3 operator  │
{% endif %}└────────┬─────────┘
         │
         ▼
┌──────────────────┐
│ Readiness Check  │
│ (health/ready)   │
└────────┬─────────┘
         │
         ├─ FAIL ──────────────┐
         │                     │
         ▼                     ▼
    Ready to Receive      Crash/Restart
    Traffic               (kubelet restarts)
         │
         ├─ Process requests
         │  (warm phase)
         │
         ├─ No traffic
         │  for 5 minutes
         │
         ▼
    Scale-to-Zero
    (Knative terminates)
         │
         ▼
    SIGTERM Signal
    (30s grace period)
         │
         ├─ Close connections
         ├─ Finish in-flight requests
         │
         ▼
    Pod Terminated
```

## Security Boundaries

```
┌─────────────────────────────────────────────────┐
│ Kubernetes Network Boundary                     │
│  - Enforced via NetworkPolicy                   │
│  - mTLS via service mesh (optional)             │
│                                                  │
│  ┌──────────────────────────────────────────┐   │
│  │ Pod Security Boundary                    │   │
│  │  - Non-root user                         │   │
│  │  - Read-only root filesystem             │   │
│  │  - Seccomp/AppArmor profiles             │   │
│  │                                          │   │
│  │  ┌────────────────────────────────────┐ │   │
│  │  │ Application Security Boundary      │ │   │
│  │  │  - Input validation                │ │   │
│  │  │  - Error handling (no secrets)     │ │   │
│  │  │  - Dependency scanning (audit)     │ │   │
│  │  └────────────────────────────────────┘ │   │
│  └──────────────────────────────────────────┘   │
│                                                  │
│  External Dependencies (Encrypted)              │
{% if feature_redis %}│  - Redis: Optional TLS                          │
{% endif %}│  - {% if feature_s3 %}S3: TLS to RustFS/AWS S3{% else %}OpenTelemetry: OTLP/gRPC{% endif %} |
└─────────────────────────────────────────────────┘
```

See `docs/SECURITY.md` for detailed security guidance.

## Performance Characteristics

| Operation | Expected Latency | Bottleneck |
|-----------|------------------|-----------|
| Health check (/health/live) | <1ms | Network RTT |
| Health ready (/health/ready) | 5-10ms | {% if feature_redis %}Redis PING{% else %}in-process check{% endif %} |
| {% if feature_s3 %}S3 Upload (1MB) | 100-500ms | Network to S3 |
| S3 Download (1MB) | 100-500ms | Network to S3 |
| S3 List (100 objects) | 50-200ms | S3 API latency |
{% endif %}Trace processing | <1ms | In-process |
| Metrics recording | <1ms | In-process |

Optimization techniques:
- Connection pooling ({% if feature_redis %}Redis, {% endif %}{% if feature_s3 %}S3{% endif %})
- Async/await with Tokio
- Minimal allocations in hot paths
- Zero-copy where possible
- Trace sampling in production

## Testing Architecture

```
Unit Tests
  │
  ├─ No external dependencies
  └─ Run in CI/CD

Integration Tests
  │
  ├─ Docker services ({% if feature_redis %}Redis, {% endif %}{% if feature_s3 %}RustFS{% endif %})
  └─ Full handler testing

E2E Tests
  │
  ├─ Kind Kubernetes cluster
  ├─ Deploy via Kustomize/FluxCD
  └─ End-to-end workflow verification
```

See `docs/TESTING.md` for detailed testing strategy.

## Deployment Architecture

{% if workload_type == "Deployment" %}
```
Git Repository
    │
    ├─ Application code
    ├─ Kubernetes manifests (deploy/base, deploy/overlays)
    ├─ Helm chart (deploy/chart)
    ├─ Configuration (config/)
    │
    ▼
FluxCD GitRepository
    │
    ├─ Polls Git every 1 minute
    │
    ▼
FluxCD Kustomization
    │
    ├─ Applies Kustomize patches (per environment)
    │
    ▼
HelmRelease
    │
    ├─ Deployment (fixed replicas)
    ├─ Service (ClusterIP / NodePort / LoadBalancer)
    ├─ PodDisruptionBudget (optional)
    ├─ Ingress (optional)
    ├─ ConfigMaps/Secrets
    │
    ▼
Pods Running on Nodes
```
{% else %}
```
Git Repository
    │
    ├─ Application code
    ├─ Kubernetes manifests (deploy/)
    ├─ Configuration (config/)
    │
    ▼
FluxCD GitRepository
    │
    ├─ Polls Git every 1 minute
    │
    ▼
FluxCD Kustomization
    │
    ├─ Applies Kustomize patches
    ├─ Template substitution
    │
    ▼
Kubernetes Apply
    │
    ├─ Create Knative Service
    ├─ Create ConfigMaps/Secrets
    ├─ Create RBAC resources
    │
    ▼
Knative Controller
    │
    ├─ Create Deployment
    ├─ Create Service
    ├─ Manage revisions
    │
    ▼
Pods Running on Nodes
```
{% endif %}

See `docs/DEPLOYMENT.md` for detailed deployment procedures.

## Next Steps

- **For Developers**: Read `docs/DEVELOPMENT.md` for local setup
- **For Operators**: Read `docs/DEPLOYMENT.md` and `docs/MONITORING.md`
- **For Security**: Read `docs/SECURITY.md` for hardening
- **For Troubleshooting**: Read `docs/TROUBLESHOOTING.md`
