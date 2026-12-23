# Monitoring Guide

Complete observability guide for {{ project_name }}, including distributed tracing, metrics, and logs.

## Table of Contents

- [Observability Stack](#observability-stack)
- [Distributed Tracing](#distributed-tracing)
- [Metrics](#metrics)
- [Logging](#logging)
- [Alerting](#alerting)
- [Dashboards](#dashboards)
- [Production Monitoring](#production-monitoring)

---

## Observability Stack

```
Application
    ├─ Traces (OTLP/gRPC) ──────────────► OTel Collector ──► Jaeger
    ├─ Metrics (Prometheus /metrics) ───► Prometheus
    └─ Logs (structured JSON) ──────────► stdout / cluster log collector
```

{% if env_local %}**Local Development** (via make local-up):
- Jaeger: http://localhost:16686
- Prometheus: http://localhost:9090
{% if feature_grafana_dashboards %}- Grafana: http://localhost:3000 (`admin` / `admin`)
{% endif %}- OpenTelemetry Collector: http://localhost:4317
{% endif %}

**Production**:
- Deployed to Kubernetes
- Managed observability platform (Grafana Cloud, Datadog, etc.)

---

## Distributed Tracing

### Overview

Distributed tracing tracks requests as they flow through services, providing:

- **Request Lifecycle**: From ingress to response
- **Service Dependencies**: Which services are called
- **Performance Bottlenecks**: Where time is spent
- **Root Cause Analysis**: Why requests fail

### Accessing Jaeger

**Local**: http://localhost:16686

**Production**: URL of your Jaeger instance

### Jaeger UI Features

1. **Search Traces**: Filter by service, operation, tags
2. **Trace View**: Timeline of spans across services
3. **Span Details**: Logs, tags, timing
4. **Comparison**: Compare multiple traces

### Trace Propagation

**Knative Compatibility**:
- **B3 Propagation**: Standard for service meshes
- **Trace ID**: Correlates all spans in a request
- **Span ID**: Identifies individual operations

**Flow**:
```
Incoming W3C traceparent / B3 headers
    ↓
http.request (server span: method, route, request_id, status)
    ├── handler.<name>
    │   ├── db.<operation>        (sqlx)
    │   ├── s3.<operation>        (OpenDAL)
    │   └── kafka.publish_task
    │       └── kafka.publish
    └── health.readiness          (debug level)
        {% if feature_redis %}├── redis.ping
        {% endif %}├── postgres.ping
        └── kafka.metadata
```

The root span is created by `tower_http::trace::TraceLayer` with
`observability::make_http_span`. It extracts incoming B3/W3C headers, records
the `x-request-id` header, and sets `http.route` from axum's `MatchedPath`.
`/metrics` is deliberately excluded so Prometheus scrapes do not create trace
volume. Health dependency spans are emitted at debug level; API handler and
dependency spans are emitted at info level.

### Viewing Traces

#### By Trace ID

```bash
# JSON logs carry trace_id and span_id on every event inside a span.
# {% if workload_type == "Deployment" %}
kubectl logs -n {{ project_name }} -l app.kubernetes.io/name={{ project_name | replace: "_", "-" }} | jq -r 'select(.trace_id) | .trace_id' | sort -u
# {% else %}
kubectl logs -n {{ project_name }} -l serving.knative.dev/service={{ project_name | replace: "_", "-" }} | jq -r 'select(.trace_id) | .trace_id' | sort -u
# {% endif %}

# Open the trace in Jaeger
# Navigate to: http://localhost:16686/trace/<trace-id>
```

#### By Service/Operation

1. Open Jaeger UI: http://localhost:16686
2. Select Service: `{{ project_name }}`
3. Select Operation: {% if generation_profile != "minimal" %}`GET /api/v1/hello`, `handler.hello`, {% endif %}`GET /health/ready`, etc.
4. Click "Find Traces"
5. Click on a trace to view details

### Custom Spans

Use `#[instrument]` for a whole handler or helper function:

```rust
use tracing::instrument;

#[instrument(name = "handler.user", skip(state), fields(user_id = %user_id))]
pub async fn user_handler(
    State(state): State<AppState>,
    Path(user_id): Path<String>,
) -> impl IntoResponse {
    // ... handler logic
}
```

Use `.instrument()` at the call site for third-party async operations that
cannot be annotated. This is what produces the `db.*`, `s3.*`, {% if feature_redis %}`redis.ping`, {% endif %}and `kafka.*` child spans:

```rust
use tracing::Instrument;

let span = tracing::info_span!(
    "db.get_user",
    otel.kind = "client",
    db.system.name = "postgresql",
    db.operation.name = "SELECT",
);
let user = sqlx::query_as::<_, User>("SELECT * FROM users WHERE id = $1")
    .bind(&user_id)
    .fetch_one(pool)
    .instrument(span)
    .await?;
```

Spawned tasks do **not** inherit the current span. Create the child span before
`tokio::spawn` and instrument the future so the work stays attached to the
request trace:

```rust
let span = tracing::info_span!(
    "kafka.publish_task",
    otel.kind = "producer",
    messaging.system = "kafka",
    messaging.destination.name = %topic,
);
tokio::spawn(async move { publisher.publish(&event).await }.instrument(span));
```

Never use `span.enter()` around an `.await`; `.instrument()` is the
async-aware equivalent.

### Trace Sampling

Sampling is configured with `APP__TELEMETRY__SAMPLER` (or
`telemetry.sampler` in TOML). The default is `parentbased_always_on`, which
respects the sampling decision from Knative's queue-proxy:

```bash
# Sample 10% of root traces (children of sampled parents stay sampled)
export APP__TELEMETRY__SAMPLER=ratio:0.1

# Sample 1% of traces
export APP__TELEMETRY__SAMPLER=ratio:0.01

# Trace all requests (development)
export APP__TELEMETRY__SAMPLER=always
```

{% if env_local %}Knative infrastructure tracing is configured separately. `make local-up`
applies `config-tracing` to `knative-serving` and `knative-eventing` so the
activator, queue-proxy, and eventing adapters send Zipkin spans to the local
collector.{% endif %}

### Trace Analysis

**Common Patterns**:

- **High Latency**: Look for slow spans (red in Jaeger)
- **Errors**: Spans with error tags
- **Cascade Failures**: Failed spans causing downstream failures
- **N+1 Queries**: Many dependency calls in one request

**PromQL for Trace Metrics**:
```promql
# High error rate
rate(spans_dropped_total[5m]) > 0.1

# Slow requests
histogram_quantile(0.99, sum(rate(spans_duration_ms_bucket[5m])) by (le))
```

---

## Metrics

### Overview

Metrics track numerical values over time for:

- **Performance**: Request latency, throughput
- **Resources**: CPU, memory, disk
- **Business**: Requests served, errors{% if feature_s3 %}, objects uploaded{% endif %}

### Built-in Metrics

The app records metrics with the `metrics` crate and exposes them through
`metrics-exporter-prometheus` at `GET /metrics`. Every metric carries the global
`service` label, whose value is the Rust crate name.

**HTTP metrics**:
```
http_requests_total (counter)              labels: service, status, route
http_request_duration_seconds (histogram)  labels: service, status, route
http_requests_in_flight (gauge)            labels: service, route
app_info (counter)                         labels: service
```

`status` is the HTTP status code. `route` is the matched axum route template
(for example `/health/live` or `/api/v1/items/{key}`), read from `MatchedPath`
in the shared metrics middleware. Raw request paths are never used as labels;
requests that match no route use the fixed value `unmatched`, so cardinality is
bounded even for scanner traffic. `http_requests_in_flight` tracks active
requests per route and returns to zero when a response is returned or the
request is cancelled. For streaming responses (the Deployment-mode
`/api/v1/stream` SSE route), timing and the in-flight gauge stop when the
handler returns the response headers; open SSE connections are tracked by
`stream_connections_active` (and `stream_connections_total`).

The latency histogram uses explicit second buckets: `0.001`, `0.005`, `0.01`,
`0.025`, `0.05`, `0.1`, `0.25`, `0.5`, `1`, `2.5`, `5`, `10`, and `+Inf`.
Using buckets instead of a summary keeps `histogram_quantile()` accurate across
replicas.

{% if feature_kafka %}
**Kafka publisher metrics**:
```
kafka_events_published_total (counter)   labels: service, topic
kafka_events_failed_total (counter)      labels: service, topic, error_type
kafka_publish_latency_ms (histogram)     labels: service, topic
```
{% endif %}
{% if feature_cron and workload_type == "Knative" %}
**Scheduled-work metric**:
```
scheduled_events_received_total (counter)  labels: service
```
{% endif %}
{% if feature_s3 and feature_bucket_notifications and workload_type == "Knative" %}
**Bucket-notification metric**:
```
bucket_notifications_received_total (counter)  labels: service, event_type, topic
```
`event_type` is the S3 event (`s3:ObjectCreated:Put`, `s3:ObjectRemoved:Delete`,
…) and `topic` is the notification Kafka topic parsed from the CloudEvent
source. The generated app dashboard groups consumption by those labels. Broker
and consumer-group lag are provided by the stock Strimzi and Redpanda
dashboards through their built-in metrics exports.
{% endif %}
{% if workload_type == "Deployment" %}
**Streaming metrics**:
```
stream_connections_total (counter)      labels: service
stream_connections_active (gauge)       labels: service
stream_heartbeats_sent_total (counter)  labels: service
```

Alert when `stream_connections_active` stays at zero for a service that is
supposed to hold long-lived connections, or when heartbeats stop increasing.
{% endif %}

CPU, memory, and disk metrics are not exposed by the app; they come from
cluster monitoring (cAdvisor, kube-state-metrics, or your platform's container
metrics).

### Accessing Prometheus

**Local**: http://localhost:9090

**Production**: URL of your Prometheus instance

### PromQL Queries

> `$service` is the Grafana template variable used by the generated dashboard.
> When querying Prometheus directly, replace it with the crate name (for
> example `service="my_service"`).

**Request rate, latency, and concurrency**:
```promql
# Requests per second
sum(rate(http_requests_total{service=~"$service"}[5m]))

# By status
sum by (status) (rate(http_requests_total{service=~"$service"}[5m]))

# By matched route template (bounded cardinality)
sum by (route) (rate(http_requests_total{service=~"$service"}[5m]))

# p95 latency (all routes)
histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{service=~"$service"}[5m])))

# p95 latency per route template
histogram_quantile(0.95, sum by (le, route) (rate(http_request_duration_seconds_bucket{service=~"$service"}[5m])))

# p99 latency for one route template
histogram_quantile(0.99, sum by (le) (rate(http_request_duration_seconds_bucket{service=~"$service",route="/health/live"}[5m])))

# In-flight requests by route
sum by (route) (http_requests_in_flight{service=~"$service"})

# Average latency (seconds) for one route
sum(rate(http_request_duration_seconds_sum{service=~"$service",route="/health/live"}[5m]))
  / clamp_min(sum(rate(http_request_duration_seconds_count{service=~"$service",route="/health/live"}[5m])), 0.001)
```
{% if generation_profile != "minimal" %}
Replace `/health/live` with `/api/v1/hello` (or `/api/v1/items/{key}` when
PostgreSQL is enabled) to target an application route. Always use the route
template for parameterized routes, never a concrete path.
{% endif %}

**Error rate**:
```promql
# Requests per second failing with 5xx
sum(rate(http_requests_total{service=~"$service",status=~"5.."}[5m]))

# Error ratio (0..1)
sum(rate(http_requests_total{service=~"$service",status=~"5.."}[5m]))
  / clamp_min(sum(rate(http_requests_total{service=~"$service"}[5m])), 0.001)
```

{% if feature_kafka %}
**Kafka publisher**:
```promql
sum by (topic) (rate(kafka_events_published_total[5m]))
sum by (topic, error_type) (rate(kafka_events_failed_total[5m]))
histogram_quantile(0.99, sum by (le, topic) (rate(kafka_publish_latency_ms_bucket[5m])))
```
{% endif %}

{% if feature_s3 and feature_bucket_notifications and workload_type == "Knative" %}
**Bucket notifications**:
```promql
sum by (topic, event_type) (rate(bucket_notifications_received_total[5m]))
```
{% endif %}

**Resource metrics** (from cluster monitoring, not the app):
```promql
# CPU usage by pod
sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="{{ target_namespace }}"}[5m]))

# Memory working set by pod
sum by (pod) (container_memory_working_set_bytes{namespace="{{ target_namespace }}"})
```
If your stack uses kube-state-metrics, `kube_pod_container_resource_requests` and
`kube_pod_container_status_restarts_total` are also useful.

### Custom Metrics

Record application metrics with the `metrics` crate macros (the app already
installs the Prometheus recorder):

```rust
use metrics::{counter, gauge, histogram};

counter!("s3_upload_total").increment(1);
histogram!("s3_upload_size_bytes").record(data.len() as f64);
gauge!("s3_active_downloads").increment(1.0);
```

Pre-register descriptions in `crates/service-core/src/observability.rs` with
`describe_counter!`/`describe_histogram!` if the metric should appear before its
first sample. Histogram buckets are configured globally in `init_metrics`
(seconds by default); use `set_buckets_for_metric` for a different unit, as the
Kafka latency histogram does for milliseconds.

### Exporting Metrics

**Endpoint**: `GET /metrics`

**Format**: OpenMetrics / Prometheus text format

**Example**:
```bash
curl http://localhost:8080/metrics
```

Output:
```
# HELP http_requests_total Total number of HTTP requests
# TYPE http_requests_total counter
http_requests_total{service="my_service",route="/health/live",status="200"} 45

# HELP http_request_duration_seconds HTTP request latency in seconds
# TYPE http_request_duration_seconds histogram
http_request_duration_seconds_bucket{service="my_service",route="/health/live",status="200",le="0.005"} 42
http_request_duration_seconds_bucket{service="my_service",route="/health/live",status="200",le="0.01"} 45
http_request_duration_seconds_bucket{service="my_service",route="/health/live",status="200",le="0.025"} 45
...
http_request_duration_seconds_sum{service="my_service",route="/health/live",status="200"} 0.15
http_request_duration_seconds_count{service="my_service",route="/health/live",status="200"} 45

# HELP http_requests_in_flight Number of HTTP requests currently being processed
# TYPE http_requests_in_flight gauge
http_requests_in_flight{service="my_service",route="/health/live"} 0
```

### Prometheus Scraping

{% if env_local %}
**Prometheus Configuration**{% if env_local %} (`deploy/dev/observability/prometheus.yaml`){% endif %}:
{% endif %}
```yaml
scrape_configs:
  - job_name: 'rust-service'
    static_configs:
      # Knative exposes 8080 directly; a Deployment Service fronts the pod
      # with workload_service_port.
      - targets: ['{{ project_name | replace: "_", "-" }}.{{ target_namespace }}.svc.cluster.local:{% if workload_type == "Deployment" %}{{ workload_service_port }}{% else %}8080{% endif %}']
    metrics_path: '/metrics'
    scrape_interval: 10s
```

**Kubernetes ServiceMonitor**:
```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: {{ project_name | replace: "_", "-" }}
  namespace: {{ target_namespace }}
spec:
  selector:
    matchLabels:
{% if workload_type == "Deployment" %}
      app.kubernetes.io/name: {{ project_name | replace: "_", "-" }}
{% else %}
      serving.knative.dev/service: {{ project_name | replace: "_", "-" }}
{% endif %}
  endpoints:
  - port: http
    path: /metrics
    interval: 15s
```

---

## Logging

### Overview

Structured logs with context:

- **JSON Format**: Machine-readable
- **Trace Correlation**: Links logs to traces
- **Severity Levels**: TRACE, DEBUG, INFO, WARN, ERROR
- **Context Fields**: Request ID, user ID, etc.

### Log Format

**JSON Log Example**:
```json
{
  "timestamp": "2024-01-15T10:30:45.123Z",
  "level": "INFO",
  "target": "{{ crate_name }}::handlers::api",
  "message": "Request received",
  "trace_id": "4bf92f3577b34da6a3ce929d0e0e4736",
  "span_id": "4d33b4a7f3ba4b6c",
  "http.method": "GET",
  "http.path": "/api/upload",
  "http.status": 200,
  "http.duration_ms": 45
}
```

### Viewing Logs

**Local**:
```bash
# Follow logs
cargo run

# With debug output
RUST_LOG=debug cargo run

# Filter by module
RUST_LOG={{ crate_name }}=debug{% if feature_redis %},redis=info{% endif %} cargo run

# JSON logs with jq
RUST_LOG=info cargo run 2>&1 | jq '.'
```

**Kubernetes**:
```bash
# Pod logs
kubectl logs -f deployment/{{ project_name }} -n {{ project_name }}

# Multiple pods
kubectl logs -f -n {{ project_name }} -l serving.knative.dev/service={{ project_name }}

# Previous revision
kubectl logs -f deployment/{{ project_name }} --previous -n {{ project_name }}

# Last 100 lines
kubectl logs --tail=100 deployment/{{ project_name }} -n {{ project_name }}

# Filter by trace ID
kubectl logs deployment/{{ project_name }} -n {{ project_name }} | grep trace-abc123
```

**Structured Log Query (jq)**:
```bash
# Find errors
kubectl logs deployment/{{ project_name }} -n {{ project_name }} | jq 'select(.level == "ERROR")'

# Find slow requests (> 1s)
kubectl logs deployment/{{ project_name }} -n {{ project_name }} | jq 'select(.http.duration_ms > 1000)'

# Group by path
kubectl logs deployment/{{ project_name }} -n {{ project_name }} | jq -r '.http.path' | sort | uniq -c
```

### Logging in Code

```rust
use tracing::{info, debug, warn, error, instrument};

#[instrument(skip_all, fields(user_id = user.id))]
pub async fn user_handler(user: User) -> Result<(), AppError> {
    info!("Processing user: {}", user.name);
    
    debug!("User data: {:?}", user.data);
    
    if user.age < 18 {
        warn!("User is underage: {}", user.id);
    }
    
    match process_user(user).await {
        Ok(_) => Ok(()),
        Err(e) => {
            error!("Failed to process user {}: {}", user.id, e);
            Err(e)
        }
    }
}
```

### Log Levels

| Level | Usage | Production |
|-------|--------|-------------|
| TRACE | Very verbose | ❌ Too noisy |
| DEBUG | Detailed info | ❌ Too noisy |
| INFO | Normal operation | ✅ Recommended |
| WARN | Warning conditions | ✅ Recommended |
| ERROR | Errors that don't crash | ✅ Recommended |

**Configure via Environment**:
```bash
# Development
RUST_LOG=debug cargo run

# Production
export APP__TELEMETRY__LOG_LEVEL=info
export RUST_LOG=info
```

---

## Alerting

### Recommended Alert Rules

**High Error Rate**:
```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: {{ project_name }}-alerts
spec:
  groups:
  - name: errors
    rules:
    - alert: HighErrorRate
      expr: sum(rate(http_requests_total{status=~"5.."}[5m])) > 0.05
      for: 5m
      annotations:
        summary: "High error rate on {{ project_name }}"
        description: "Error rate is {% raw %}{{ $value }}{% endraw %} errors/sec for the last 5 minutes"
      labels:
        severity: warning
```

**High Latency**:
```yaml
    - alert: HighLatency
      expr: histogram_quantile(0.95, sum(rate(http_request_duration_seconds_bucket[5m])) by (le)) > 1
      for: 5m
      annotations:
        summary: "High latency on {{ project_name }}"
        description: "95th percentile latency is {% raw %}{{ $value }}{% endraw %}s"
      labels:
        severity: warning
```

**Scrape target down**:
```yaml
    - alert: TargetDown
      expr: up == 0
      for: 2m
      annotations:
        summary: "Prometheus target is down"
        description: "{% raw %}{{ $labels.job }}{% endraw %} has been unreachable for 2 minutes"
      labels:
        severity: critical
```

### Slack Integration

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: slack-webhook
stringData:
  url: https://hooks.slack.com/services/...
---
apiVersion: notification.toolkit.fluxcd.io/v1beta1
kind: Provider
metadata:
  name: slack
spec:
  type: slack
  channel: alerts
  secretRef:
    name: slack-webhook
```

### PagerDuty Integration

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: pagerduty
stringData:
  integrationKey: YOUR_KEY
---
apiVersion: notification.toolkit.fluxcd.io/v1beta1
kind: Provider
metadata:
  name: pagerduty
spec:
  type: pagerduty
  secretRef:
    name: pagerduty
```

---

## Dashboards

{% if feature_grafana_dashboards %}
The generated project ships a Grafana dashboard as a labeled ConfigMap
(`deploy/components/grafana-dashboards`) and provisions it automatically in the
local dev stack. See [`docs/GRAFANA_DASHBOARDS.md`](GRAFANA_DASHBOARDS.md) for
the sidecar contract, production wiring, and customization.
{% endif %}

### Metric contract

The application exports these metrics from `/metrics`:

| Metric | Type | Labels |
|---|---|---|
| `http_requests_total` | counter | `service`, `status`, `route` |
| `http_request_duration_seconds` | histogram | `service`, `status`, `route` |
| `http_requests_in_flight` | gauge | `service`, `route` |
| `app_info` | counter | `service` |
{% if feature_kafka %}| `kafka_events_published_total` | counter | `service`, `topic` |
| `kafka_events_failed_total` | counter | `service`, `topic`, `error_type` |
| `kafka_publish_latency_ms` | histogram | `service`, `topic` |
{% endif %}{% if feature_cron and workload_type == "Knative" %}| `scheduled_events_received_total` | counter | `service` |
{% endif %}{% if feature_s3 and feature_bucket_notifications and workload_type == "Knative" %}| `bucket_notifications_received_total` | counter | `service`, `event_type`, `topic` |
{% endif %}{% if workload_type == "Deployment" %}| `stream_connections_total` | counter | `service` |
| `stream_connections_active` | gauge | `service` |
| `stream_heartbeats_sent_total` | counter | `service` |
{% endif %}

`service` is a global label whose value is the Rust crate name. CPU and memory
are collected by Kubernetes/cAdvisor (or kube-state-metrics), not by the
application.

**Example panels**:

1. **Request rate**: `sum(rate(http_requests_total{service=~"$service"}[$__rate_interval]))`
2. **Error ratio**: `sum(rate(http_requests_total{service=~"$service",status=~"5.."}[$__rate_interval])) / clamp_min(sum(rate(http_requests_total{service=~"$service"}[$__rate_interval])), 0.001)`
3. **p95 latency**: `histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{service=~"$service"}[$__rate_interval])))`
4. **p95 latency by route**: `histogram_quantile(0.95, sum by (le, route) (rate(http_request_duration_seconds_bucket{service=~"$service"}[$__rate_interval])))`
5. **In-flight requests by route**: `sum by (route) (http_requests_in_flight{service=~"$service"})`
6. **Targets up**: `sum(up{job=~"$job"})`

{% if feature_postgres %}For CNPG PostgreSQL panels, use the official dashboard described in
[`docs/POSTGRES_MONITORING.md`](POSTGRES_MONITORING.md).{% endif %}

---

## Production Monitoring

### Key Metrics to Monitor

**Service Health**:
- Request success rate (> 99.9%)
- P95 latency (< 500ms)
- Error rate (< 0.1%)

**Resource Utilization**:
- CPU < 70%
- Memory < 80%
- Disk < 90%

**Dependencies**:
{% if feature_redis %}- Redis connection success rate
{% endif %}{% if feature_s3 %}- S3 operation success rate{% endif %}
- OpenTelemetry exporter health

### SLIs and SLOs

**SLI (Service Level Indicator)**:
- Metric: `http_requests_total{status=~"2.."} / http_requests_total`
- Time window: 7 days rolling

**SLO (Service Level Objective)**:
- Target: 99.9% success rate
- Budget: 0.1% error budget per week

**Error Budget Calculation**:
- Requests/week: 1,000,000
- Allowed errors: 1,000
- Current errors: 50
- Remaining budget: 950 errors

### Runbooks

**High Error Rate**:
1. Check recent deployments
2. Review error logs
3. Check dependencies ({% if feature_redis %}Redis{% if feature_s3 %}, {% endif %}{% endif %}{% if feature_s3 %}S3{% endif %}{% unless feature_redis or feature_s3 %}none for a stateless service{% endunless %})
4. Scale up if resource constrained
5. Rollback if needed

**High Latency**:
1. Check traces in Jaeger
2. Identify slow operation
3. Check resource utilization
4. Review dependency query performance
5. Scale up or optimize code

**Pod Not Ready**:
1. Describe pod: `kubectl describe pod <pod-name>`
2. Check pod logs
3. Verify ConfigMaps and Secrets
4. Check image pull errors
5. Restart deployment

---

## Next Steps

- **API Docs**: See `docs/API.md`
- **Development**: See `docs/DEVELOPMENT.md`
- **Troubleshooting**: See `docs/TROUBLESHOOTING.md`
- **Security**: See `docs/SECURITY.md`
