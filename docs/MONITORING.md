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
    │
    ├─ Traces (OTLP/gRPC)
    ├─ Metrics (OTLP/gRPC)
    └─ Logs (Structured JSON)
         │
         ▼
┌────────────────────────┐
│ OpenTelemetry        │
│ Collector            │
└────────┬───────────────┘
         │
    ┌────┼────┐
    │         │         │
    ▼         ▼         ▼
┌──────┐  ┌─────┐  ┌──────┐
│Jaeger│  │Prometheus│
│Traces│  │Metrics│  │Loki │
└──────┘  └─────┘  │Logs │
                     └──────┘
```

**Local Development** (via make local-up):
- Jaeger: http://localhost:16686
- Prometheus: http://localhost:9090
- OpenTelemetry Collector: http://localhost:4317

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
        ├── redis.ping
        ├── postgres.ping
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
3. Select Operation: `GET /api/v1/hello`, `handler.hello`, `GET /health/ready`, etc.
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
cannot be annotated. This is what produces the `db.*`, `s3.*`, `redis.ping`,
and `kafka.*` child spans:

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

Knative infrastructure tracing is configured separately. `make local-up`
applies `config-tracing` to `knative-serving` and `knative-eventing` so the
activator, queue-proxy, and eventing adapters send Zipkin spans to the local
collector.

### Trace Analysis

**Common Patterns**:

- **High Latency**: Look for slow spans (red in Jaeger)
- **Errors**: Spans with error tags
- **Cascade Failures**: Failed spans causing downstream failures
- **N+1 Queries**: Many Redis calls in one request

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

**HTTP Metrics**:
```
http_request_duration_seconds (histogram)
http_request_total (counter)
http_active_requests (gauge)
```

**Tags**:
- `method`: HTTP method (GET, POST, etc.)
- `path`: Request path
- `status`: HTTP status code (200, 404, 500, etc.)

{% if workload_type == "Deployment" %}
**Streaming Metrics**:
```
stream_connections_total (counter)
stream_connections_active (gauge)
stream_heartbeats_sent_total (counter)
```

Alert when `stream_connections_active` stays at zero for a service that is
supposed to hold long-lived connections, or when heartbeats stop increasing.
{% endif %}

### Accessing Prometheus

**Local**: http://localhost:9090

**Production**: URL of your Prometheus instance

### PromQL Queries

**Request Rate**:
```promql
# Requests per second
rate(http_request_total[1m])

# Requests by path
sum(rate(http_request_total[5m])) by (path)

# 95th percentile latency
histogram_quantile(0.95, sum(rate(http_request_duration_seconds_bucket[5m])) by (le, path))
```

**Error Rate**:
```promql
# Error rate
rate(http_request_total{status=~"5.."}[5m])

# Error rate by path
sum(rate(http_request_total{status=~"5.."}[5m])) by (path)

# Error percentage
sum(rate(http_request_total{status=~"5.."}[5m])) / sum(rate(http_request_total[5m])) * 100
```

{% if feature_s3 %}

**S3 Metrics** (if custom metrics added):
```promql
# Upload rate
rate(s3_upload_total[5m])

# Download latency
histogram_quantile(0.99, s3_download_duration_seconds_bucket)

# Failed S3 operations
rate(s3_operation_total{status="error"}[5m])
```

{% endif %}

**Resource Metrics**:
```promql
# CPU usage
rate(process_cpu_seconds_total[1m])

# Memory usage
process_resident_memory_bytes

# Disk I/O
rate(process_io_read_bytes_total[1m])
```

### Custom Metrics

Create custom metrics:

```rust
use opentelemetry::{global, metrics::{Counter, Histogram, Gauge}};

pub struct MyMetrics {
    pub upload_counter: Counter<u64>,
    pub upload_size_histogram: Histogram<u64>,
    pub active_downloads: Gauge<u64>,
}

impl MyMetrics {
    pub fn new() -> Self {
        let meter = global::meter("{{ crate_name }}");
        
        Self {
            upload_counter: meter
                .u64_counter("s3_upload_total")
                .with_description("Total S3 uploads")
                .init(),
            upload_size_histogram: meter
                .u64_histogram("s3_upload_size_bytes")
                .with_description("S3 upload size distribution")
                .init(),
            active_downloads: meter
                .u64_gauge("s3_active_downloads")
                .with_description("Number of active S3 downloads")
                .init(),
        }
    }
}

// Use in handler
pub async fn upload_handler(
    State(state): State<AppState>,
) -> impl IntoResponse {
    let metrics = MyMetrics::new();
    
    // Record upload
    metrics.upload_counter.add(1, &[]);
    metrics.upload_size_record(data.len(), &[]);
    
    Ok(Json(json!({"status": "ok"})))
}
```

### Exporting Metrics

**Endpoint**: `GET /metrics`

**Format**: OpenMetrics / Prometheus text format

**Example**:
```bash
curl http://localhost:8080/metrics
```

Output:
```
# HELP http_request_duration_seconds HTTP request latency
# TYPE http_request_duration_seconds histogram
http_request_duration_seconds_bucket{method="GET",path="/health/live",le="0.005"} 42
http_request_duration_seconds_bucket{method="GET",path="/health/live",le="0.01"} 45
http_request_duration_seconds_bucket{method="GET",path="/health/live",le="0.025"} 45
...
http_request_duration_seconds_sum{method="GET",path="/health/live"} 0.15
http_request_duration_seconds_count{method="GET",path="/health/live"} 45
```

### Prometheus Scraping

**Prometheus Configuration** (`deploy/dev/observability/prometheus.yaml.liquid`):
```yaml
scrape_configs:
  - job_name: '{{ project_name }}'
    static_configs:
      - targets: ['host.docker.internal:8080']
    scrape_interval: 15s
```

**Kubernetes ServiceMonitor**:
```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: {{ project_name }}
  namespace: {{ project_name }}
spec:
  selector:
    matchLabels:
      serving.knative.dev/service: {{ project_name }}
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
RUST_LOG={{ crate_name }}=debug,redis=info cargo run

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
      expr: rate(http_request_total{status=~"5.."}[5m]) > 0.05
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

**Pod Not Ready**:
```yaml
    - alert: PodNotReady
      expr: knative_pod_status{status!="Ready"} > 0
      for: 2m
      annotations:
        summary: "Pod not ready"
        description: "{% raw %}{{ $value }}{% endraw %} pods not ready"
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

### Grafana Dashboard Example

**Recommended Panels**:

1. **Request Rate**: `sum(rate(http_request_total[5m])) by (path)`
2. **Error Rate**: `sum(rate(http_request_total{status=~"5.."}[5m])) by (path)`
3. **P95 Latency**: `histogram_quantile(0.95, sum(rate(http_request_duration_seconds_bucket[5m])) by (le, path))`
4. **Active Requests**: `http_active_requests`
5. **CPU Usage**: `rate(process_cpu_seconds_total[1m]) * 100`
6. **Memory Usage**: `process_resident_memory_bytes`
7. **Error Log Count**: `count_over_time({level="error"}[5m])`
{% if feature_s3 %}8. **S3 Upload Rate**: `rate(s3_upload_total[5m])`
9. **S3 Operation Latency**: `histogram_quantile(0.99, s3_operation_duration_seconds_bucket)`{% endif %}

### Dashboard JSON Template

Import into Grafana:

```json
{
  "dashboard": {
    "title": "{{ project_name }} Dashboard",
    "panels": [
      {
        "title": "Request Rate",
        "targets": [
          {
            "expr": "sum(rate(http_request_total[5m])) by (path)",
            "legendFormat": "{% raw %}{{ path }}{% endraw %}"
          }
        ],
        "type": "graph"
      },
      {
        "title": "Error Rate",
        "targets": [
          {
            "expr": "sum(rate(http_request_total{status=~\"5..\"}[5m]))",
            "legendFormat": "Errors"
          }
        ],
        "type": "graph"
      },
      {
        "title": "P95 Latency",
        "targets": [
          {
            "expr": "histogram_quantile(0.95, sum(rate(http_request_duration_seconds_bucket[5m])) by (le))",
            "legendFormat": "P95"
          }
        ],
        "type": "graph"
      }
    ]
  }
}
```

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
- Redis connection success rate
{% if feature_s3 %}- S3 operation success rate{% endif %}
- OpenTelemetry exporter health

### SLIs and SLOs

**SLI (Service Level Indicator)**:
- Metric: `http_request_total{status="200"} / http_request_total`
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
3. Check dependencies (Redis{% if feature_s3 %}, S3{% endif %})
4. Scale up if resource constrained
5. Rollback if needed

**High Latency**:
1. Check traces in Jaeger
2. Identify slow operation
3. Check resource utilization
4. Review database/Redis query performance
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
