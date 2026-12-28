# Quick Reference: Features at a Glance

## HTTP API Endpoints
| Endpoint | Method | Purpose | Required |
|----------|--------|---------|----------|
| `/health/live` | GET | Liveness probe (always succeeds) | Required |
| `/health/ready` | GET | Readiness probe ({% if feature_redis %}checks Redis{% if feature_postgres %} and PostgreSQL{% endif %}{% elsif feature_postgres %}checks PostgreSQL{% else %}no external dependencies{% endif %}) | Required |
{%- if generation_profile != "minimal" %}
| `/api/v1/hello` | GET | Example versioned endpoint | Example |
{%- endif %}
| `/` | POST | CloudEvents sink (Kafka, HTTP sources) | Built-in |
| `/api/v1/storage/example` | POST | S3 storage demo | Optional (S3 feature) |
| `/metrics` | GET | Prometheus metrics | Built-in |
{%- if generation_profile != "minimal" %}
| `/swagger-ui` | GET | OpenAPI documentation | Built-in |
{%- endif %}

## Core Features

### Observability (Built-in)
- **Distributed Tracing**: OpenTelemetry → Jaeger (B3 headers for {% if workload_type == "Deployment" %}HTTP clients{% else %}Knative{% endif %})
- **Metrics**: Prometheus-compatible HTTP request metrics
- **Logging**: Structured JSON logs with trace ID correlation
- **Alerting**: Examples for Slack, PagerDuty

### Storage
- **S3-Compatible** (Optional, OpenDAL): RustFS, AWS S3, GCS
{% if feature_redis %}- **Redis** (Optional): Caching, sessions, temporary data
{% endif %}
### Database
- **PostgreSQL**: Managed via CloudNativePG operator (not app-integrated)
  - HA with multi-instance clustering
  - Automated backups with PITR
  - Monitoring and alerting

### Events & Messaging
- **CloudEvents**: Automatic format conversion
{% if workload_type == "Knative" %}
- **Kafka**: Event source via Knative Eventing
- **DLQ**: Dead Letter Queue for failed events
- **Consumer Scaling**: Automatic to match partitions
{% endif %}

### Deployment & Infrastructure
{% if workload_type == "Deployment" %}
- **Deployment**: Fixed replicas, RollingUpdate or Recreate strategy, PodDisruptionBudget
- **Ingress / LoadBalancer**: Optional standard Kubernetes Ingress
{% else %}
- **Knative Serving**: Auto-scaling (min 1, max 100, scale-to-zero)
{% endif %}
- **FluxCD**: Git-driven deployment
- **Docker**: Multi-stage, optimized builds
- **Kustomize**: Base + overlays (dev/staging/prod)

## Configuration

### Three-Tier Hierarchy
1. Environment variables (`APP__*` prefix) - Highest priority
2. Environment-specific TOML files (`config/{env}.toml`)
3. Hardcoded defaults - Lowest priority

### Configurable Parameters
- Server: `host`, `port` (default: 0.0.0.0:8080)
{% if feature_redis %}- Redis: `url` (required when enabled)
{% endif %}- Telemetry: `otlp_endpoint`, `service_name`, `log_level`
- S3: `endpoint`, `bucket`, `region` (if S3 feature enabled)

## Testing

### Test Types
- **Unit Tests**: `#[test]`, `#[tokio::test]`
- **Integration Tests**: With enabled dependencies (Redis/S3/PostgreSQL)
- **E2E Tests**: Kind cluster + Kubernetes deployment scripts

### Development Environment
{% if env_local %}
```bash
{% if env_local %}
make local-up      # Start Kind{% if workload_type == "Knative" %} + Knative{% endif %}{% if feature_redis %} + Redis{% endif %} + RustFS + Kafka + PostgreSQL{% if feature_keda and event_source_kafka and workload_type == "Knative" %} + KEDA{% endif %}
{% endif %}
{% if env_local %}
make dev-logs    # Follow service logs
{% endif %}
cargo test       # Run all tests
```
{% else %}
```bash
cargo test       # Run all tests
```
{% endif %}

## Technology Stack Summary

| Category | Technology |
|----------|------------|
| Language | Rust 1.94+ |
| Runtime | Tokio 1.41+ |
| Web Framework | Axum 0.8 |
| Observability | OpenTelemetry 0.33 + Jaeger + Prometheus |
| Storage | {% if feature_redis %}Redis 0.24, {% endif %}OpenDAL 0.60 |
| Database | PostgreSQL (CloudNativePG 1.28.0) |
| Events | {% if workload_type == "Deployment" %}CloudEvents HTTP sink{% else %}Kafka + Knative Eventing{% endif %} |
| Deployment | {% if workload_type == "Deployment" %}Deployment + Service + PDB{% else %}Knative Serving{% endif %} + FluxCD + Docker |
| IaC | Kustomize + YAML |

## Key Characteristics

### What It Does Well
- Enterprise observability (traces, metrics, logs)
- Kubernetes-native deployment ({% if workload_type == "Deployment" %}long-running Deployment{% else %}Knative{% endif %})
- GitOps infrastructure (FluxCD)
- Event-driven architectures (Kafka)
- Production database with HA/backups
- Cloud-agnostic storage (S3 abstraction)

### What It Doesn't Include
- Application-level database integration (ORM, migrations)
- Authentication/Authorization (JWT, OAuth2)
- Kafka event publishing (consume-only)
- Business logic (intentionally minimal)
- Multi-cluster deployment patterns

## Production Readiness Checklist

- ✅ Security hardening (non-root, read-only FS, secrets management)
- ✅ High availability (graceful shutdown, health checks, failover)
- ✅ Disaster recovery (automated backups, PITR, recovery docs)
- ✅ Comprehensive observability (tracing, metrics, logging)
- ✅ Infrastructure as Code (GitOps, immutable)
- ✅ Testing & quality (unit, integration, E2E)
- ✅ Documentation (architecture, deployment, operations)

## Getting Started

### Generate from Template
```bash
cargo generate --git https://github.com/your-org/rust-knative-flux-template
```

The answers are recorded in `.cargo-generate/values.toml`; pull later template
changes with `make template-update` (`APPLY=1` to merge, `NAME=<slug>` for one
service). See `docs/UPGRADING.md`.

### Select Features
- **Project name**: Your service name
- **S3 storage**: true/false (optional)
- **Image updates**: true/false (FluxCD automation)
- **Namespace**: Kubernetes namespace
- **GitHub**: org, repo, branch

### Minimal Development Setup
```bash
{% if env_local %}# Start full development environment
{% if env_local %}
make local-up
{% endif %}

{% endif %}# Build and test
cargo build
cargo test

# Run locally
cargo run
{% if env_local %}
# View observability
# Jaeger: http://localhost:16686
# Prometheus: http://localhost:9090
{% if feature_grafana_dashboards %}# Grafana: http://localhost:3000 (admin/admin)
{% endif %}{% endif %}
```

## Documentation Files

- **ARCHITECTURE.md** - System design and component breakdown
- **DEPLOYMENT.md** - Production deployment procedures
{% if workload_type == "Deployment" %}
- **LONG_RUNNING_WORKLOADS.md** - Deployment values, ingress, and SSE
{% endif %}
- **MONITORING.md** - Observability setup and dashboards
{% if feature_grafana_dashboards %}
- **GRAFANA_DASHBOARDS.md** - Dashboard provisioning and customization
{% endif %}
{% if event_source_kafka and workload_type == "Knative" %}
- **KAFKA_EVENTING.md** - Event-driven architecture guide
{% endif %}
{% if feature_keda and event_source_kafka and workload_type == "Knative" %}
- **KEDA_AUTOSCALING.md** - Kafka consumer lag autoscaling and rebalance caveats
{% endif %}
- **POSTGRES.md** - Database operations and backup/recovery
- **SECURITY.md** - Security hardening guide
- **TESTING.md** - Testing strategy and examples
- **TROUBLESHOOTING.md** - Operations runbooks
- **FEATURE_ANALYSIS.md** - This comprehensive analysis
