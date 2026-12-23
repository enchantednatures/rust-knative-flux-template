# Flagger Canary Release Promotion

This project uses [Flagger](https://flagger.app) for automated canary release promotion
with Knative Serving. The `ksvc` chart renders the `Canary` from the
`services.app.flagger` HelmRelease values; the template does not ship a
standalone `Canary` manifest. When a new image is deployed, Flagger gradually
shifts traffic to the new revision while evaluating metric gates and running k6
load-test webhooks. If any gate fails, the rollout is automatically rolled back.

## Prerequisites

1. **Flagger operator + k6 loadtester** installed cluster-wide (see
   [Installing the Flagger Operator](#installing-the-flagger-operator)).
   The shipped operator Kustomization installs the operator plus Grafana's
   `flagger-k6-webhook` chart as HelmRelease/Deployment/Service
   `k6-loadtester` in `flagger-system` on port 80.

2. **A Prometheus reachable from Flagger in every environment that runs canaries.**
   Without it, every metric gate check fails and — after `threshold` (5) consecutive
   failures — Flagger rolls back and halts rollouts (safe, but no new revision is
   ever promoted).

   The custom metric gate address is configured **per environment** at generation time:

   | Variable | Used by | Default |
   |----------|---------|---------|
   | `flagger_prometheus_url_staging` | staging overlay patch (custom metric gate) | `http://prometheus.observability.svc.cluster.local:9090` |
   | `flagger_prometheus_url_prod` | prod overlay patch (custom metric gate) | same dev URL |
   | `flagger_operator_metrics_server` | Flagger operator `metricsServer` — data source for the builtin success-rate/p99 gates | same dev URL |

{% if env_local %}
   The default points at the **dev-only** observability stack (`deploy/dev/observability/`,
{% endif %}
{% if env_local %}
   installed by `make dev-observability`). Staging/prod clusters typically have no such
{% endif %}
   endpoint — set each environment's real Prometheus URL during generation. To change it
   after generation, edit the `MetricTemplate` address patch in
   `deploy/overlays/{staging,prod}/kustomization.yaml` — that patch is the source of
   truth; the fallback address in `deploy/components/flagger/metric-templates.yaml` is
   overridden by it. The dev overlay uses the fallback (dev observability) address.

3. **Prometheus must scrape the Kourier gateway.** Flagger's builtin Knative
   gates query the gateway's Envoy stats, which it exposes under `prometheus.io/*`
   annotations (port 9000, path `/stats/prometheus`). The dev observability stack
   ships an annotation-based scrape job for this; any Prometheus scraping those
   annotations works.

4. **The shipped `k6-loadtester` endpoint when `loadTest.enabled` is true (the
   default).** The chart renders k6 webhook scripts and derives both webhook
   URLs from the top-level `flagger.loadTester` values. The operator
   Kustomization deploys `k6-loadtester` (Grafana's `flagger-k6-webhook`
   chart) in `flagger-system` with Service port 80 forwarding to the
   container's 8000 and endpoint `/launch-test`, matching the generated
   defaults (`http://k6-loadtester.flagger-system/launch-test`). The stock
   flagger.app loadtester chart is not installed because it ships
   `hey`/`wrk`/`ghz` (no k6) and has no `/launch-test` endpoint. To use a
   different k6-capable load tester, update the generation-time variables
   below or the HelmRelease `flagger.loadTester.*` values.

## Generation-Time Flagger Variables

All prompts are conditional on `feature_flagger = true` and apply to Knative
workloads (ignored for `Deployment`).

| Variable | Chart value | Default | Purpose |
|----------|-------------|---------|---------|
| `canary_success_rate_threshold` | `services.app.flagger.metrics.successRateThreshold` | `99` | Min HTTP success rate % |
| `canary_latency_threshold_ms` | `services.app.flagger.metrics.latencyP99ThresholdMs` | `500` | Max p99 latency (ms) |
| `flagger_load_tester_namespace` | `flagger.loadTester.namespace` | `flagger-system` | Load-tester Service namespace |
| `flagger_load_tester_service_name` | `flagger.loadTester.serviceName` | `k6-loadtester` | Load-tester Service name |
| `flagger_load_tester_scheme` | `flagger.loadTester.scheme` | `http` | `http` or `https` |
| `flagger_load_tester_port` | `flagger.loadTester.port` | `80` | Load-tester Service port |
| `flagger_load_tester_path` | `flagger.loadTester.path` | `/launch-test` | k6 launch endpoint path |
| `flagger_load_test_smoke_path` | `services.app.flagger.loadTest.smokePath` | `/health/live` | Pre-rollout smoke path |
| `flagger_load_test_path` | `services.app.flagger.loadTest.path` | `/health/live` | Rollout load-test path (must be a GET route that returns 2xx) |
| `flagger_load_test_smoke_timeout` | `services.app.flagger.loadTest.smokeTimeout` | `1m` | Smoke webhook timeout |
| `flagger_load_test_timeout` | `services.app.flagger.loadTest.timeout` | `5m` | Load-test webhook timeout |

After generation, edit these values in `deploy/base/helmrelease.yaml`
(`spec.values.flagger.loadTester.*` and
`spec.values.services.app.flagger.*`).

## How It Works

```
New image pushed
  → Flux ImageUpdateAutomation updates the image tag in deploy/base/helmrelease.yaml
  → Flux reconciles the HelmRelease → ksvc chart renders the Canary
  → Knative creates new revision
  → Flagger detects new revision → starts canary analysis

  Step 0 — Smoke test (pre-rollout):
    → k6 webhook hits the configured smokePath on the service (5 checks)
    → Non-zero exit? → Abort immediately, no traffic shifted

  Step 1..N — Load test + metric gates (rollout, every 1 minute):
    → k6 webhook generates traffic (Flagger applies the analysis weights)
    → Prometheus gates checked: success rate ≥ {{ canary_success_rate_threshold }}%,
      p99 latency ≤ {{ canary_latency_threshold_ms }}ms, custom metric ≥ 0
    → All pass? → Advance traffic by 10% (10% → 20% → ... → 50%)
    → Any fail 5× in a row? → Rollback to previous revision

  Final step — Promotion:
    → Traffic at 50% with no failures → shift 100% to new revision
    → Retire the previous primary revision
```

No service mesh is required. Flagger uses Knative's native
`spec.traffic` revision-based traffic splitting.

### Chart-managed Canary and postRenderer

`feature_flagger` writes:

- top-level `flagger.loadTester.{namespace,serviceName,scheme,port,path}` in
  `deploy/base/helmrelease.yaml`
- `services.app.flagger.{enabled,analysis,metrics,loadTest}` in
  `deploy/base/helmrelease.yaml`

The ksvc chart owns the `Canary` object (name `<project>` with
`targetRef` pointing at the Knative Service) and renders the two builtin
metric gates plus the k6 smoke/load webhooks. A HelmRelease postRenderer
appends the project's custom metric gate to the chart-rendered Canary, and the
`deploy/components/flagger` Kustomize component supplies only the matching
`MetricTemplate` (`custom-metric`) in the app namespace. The templates are
namespace-less refs resolved in the Canary's namespace; do not add
`namespace: flagger-system` or a second Canary.

## Load Testing

The chart analysis uses k6 scripts embedded in the webhook metadata
(`k6 run --out json /dev/stdin`). Both webhooks post to the URL derived from
`flagger.loadTester` (for example
`http://k6-loadtester.flagger-system/launch-test`). The chart's default k6
scripts call `<service>-canary.<namespace>.svc.<clusterDomain>`, which exists
for service-mesh providers but **not** for the Knative provider (Flagger
splits traffic on the target Knative Service directly using its
`flagger.app/primary-revision` annotation). The HelmRelease postRenderer
therefore replaces both webhook scripts so they call the Knative Service FQDN
`<service>.<target_namespace>.svc.cluster.local` while keeping the chart-owned
webhook URLs, timeouts, `smokePath`, and `path`.

### Webhook configuration

| Webhook | Stage | Path | Timeout value | Chart value |
|---------|-------|------|---------------|-------------|
| smoke-test | pre-rollout | `{{ flagger_load_test_smoke_path }}` | `{{ flagger_load_test_smoke_timeout }}` | `loadTest.smokePath` / `loadTest.smokeTimeout` |
| load-test | rollout | `{{ flagger_load_test_path }}` | `{{ flagger_load_test_timeout }}` | `loadTest.path` / `loadTest.timeout` |

Both generated defaults use `GET /health/live` (the root `/` route is
POST-only for CloudEvents, so it returns 405 to the k6 GET). The postRenderer
load-test script uses 10 virtual users for `1m`, a 500 ms p95 threshold, and a
1% error-rate threshold; the smoke script runs 5 iterations and asserts every
check returns HTTP 200 (so DNS or non-2xx errors fail the pre-rollout check).
Tune the scripts in the Canary postRenderer in
`deploy/base/helmrelease.yaml` (the chart's `loadTest.script`/`vus`/`duration`
values are superseded by that postRenderer for the Knative provider). Set
`services.app.flagger.loadTest.webhookUrl` to override the derived load-tester
URL for a single service, or set `flagger.loadTester.*` to change it everywhere.
Disabling `loadTest.enabled` also requires removing the two webhook-script
patch operations from the postRenderer.

## Metric Gates

Each 1-minute analysis step must pass all Prometheus metric gates:

| Gate | Threshold | Query source |
|------|-----------|-------------|
| HTTP success rate | ≥ {{ canary_success_rate_threshold }}% | Builtin Flagger observer — Kourier gateway Envoy stats |
| p99 latency | ≤ {{ canary_latency_threshold_ms }}ms | Builtin Flagger observer — Envoy upstream request time |
| Custom app metric | ≥ 0 | Placeholder `MetricTemplate` (postRenderer gate) |

Thresholds live in `deploy/base/helmrelease.yaml` under
`services.app.flagger.metrics` (builtins) and the Canary postRenderer
(`thresholdRange` for the custom gate).

Gates 1-2 use Flagger's **builtin observers** (no `templateRef`): for the Knative
provider they query Kourier gateway Envoy stats through the operator's metrics
server (`flagger_operator_metrics_server`). The gateway must be scraped via its
`prometheus.io/*` annotations — the dev observability stack ships that scrape job.

The application's own `/metrics` endpoint also exports
`http_requests_total` and a true histogram `http_request_duration_seconds`
(buckets 1ms–10s) with bounded `route` template labels such as `/health/live`
or `/api/v1/items/{key}`; unmatched requests use the fixed `unmatched` label,
so raw paths never enter Prometheus. If you want a canary gate on app-measured
latency instead of the gateway's Envoy stats, point the custom MetricTemplate
at the application histogram:

```promql
# App-measured p99 latency in seconds for one route template
histogram_quantile(0.99,
  sum by (le) (rate(http_request_duration_seconds_bucket{service="{{ crate_name }}",route="/health/live"}[5m]))
)
```

Use the custom gate's `thresholdRange.max` to enforce the threshold (Flagger
substitutes `{% raw %}{{ interval }}{% endraw %}` when it evaluates the template).

The custom gate uses a `MetricTemplate` (`custom-metric`) whose provider
address is patched **per environment** in
`deploy/overlays/{staging,prod}/kustomization.yaml` (JSON6902 patch targeting
`kind: MetricTemplate`), so staging and prod can point at different Prometheus
instances. See [Prerequisites](#prerequisites).

MetricTemplates declare the **app namespace** explicitly (the overlays do not
use a global namespace transformer), and the `templateRef` appended by the
postRenderer intentionally omits `namespace` — Flagger resolves namespace-less
templateRefs against the Canary's own namespace. Do not re-add
`namespace: flagger-system`: the templates do not live there, and Flagger
resolves explicit namespaces strictly (no fallback).

## Installing the Flagger Operator

Flagger is a cluster-wide controller. Install it **once per cluster** using the provided
FluxCD Kustomization — not per application or namespace. The chart floor is **1.41.0**:
earlier releases predate the Knative provider. `make bootstrap <env>` includes this
Kustomization automatically for `staging` and `prod` (and Knative `dev`), or apply it
manually:

```bash
# Apply the Flagger operator Kustomization to your flux-system
kubectl apply -f deploy/flux/flagger-kustomization.yaml

# Verify the operator is running
kubectl rollout status deploy/flagger -n flagger-system
kubectl rollout status deploy/k6-loadtester -n flagger-system
```

The operator HelmReleases are in `deploy/infrastructure/flagger/operator/`.

> **Important:** The app FluxCD Kustomizations (`deploy/flux/kustomization-{env}.yaml`) have a
> `dependsOn` section with `[{name: flagger}]` so Flux will always install the operator before
> applying the `Canary` object. If you're installing manually, apply the operator first.

## Monitoring a Canary Rollout

```bash
# Watch canary status — shows current phase, traffic weights, and metric values
kubectl describe canary {{ project_name | replace: "_", "-" }} -n <namespace>

# Stream Flagger operator logs
kubectl logs -n flagger-system deploy/flagger -f

# Stream load tester logs (shows load test output during analysis)
kubectl logs -n flagger-system deploy/k6-loadtester -f

# List all canaries across namespaces
kubectl get canaries -A
```

### Canary Phase Reference

| Phase | Meaning |
|-------|---------|
| `Initialized` | Flagger has detected the service and is waiting for a new revision |
| `Progressing` | Canary analysis running; traffic shifting in steps |
| `Succeeded` | Promotion complete; canary revision is now primary |
| `Failed` | Metric gates failed `threshold` times; rolled back to primary |
| `Waiting` | Waiting for a new revision to become Ready |

## Pausing and Resuming

```bash
# Pause a canary mid-rollout (halts traffic shifting)
kubectl annotate canary/{{ project_name | replace: "_", "-" }} \
  flagger.app/canary.paused="true" -n <namespace>

# Resume a paused canary
kubectl annotate canary/{{ project_name | replace: "_", "-" }} \
  flagger.app/canary.paused- -n <namespace>
```

## Manual Rollback

Flagger rolls back automatically when metric gates or load-test webhooks fail. To force an
immediate rollback:

```bash
# Delete the Canary object — Flagger shifts 100% traffic back to primary revision
kubectl delete canary/{{ project_name | replace: "_", "-" }} -n <namespace>

# Re-apply after fixing the issue
{% if env_staging %}
kubectl apply -k deploy/overlays/staging  # or prod
{% endif %}
```

## Customizing Analysis Parameters

Edit the chart values in `deploy/base/helmrelease.yaml`:

```yaml
services:
  app:
    flagger:
      enabled: true
      analysis:
        interval: 1m          # how often to evaluate metrics and run the load test
        threshold: 5          # consecutive failures before rollback
        maxWeight: 50         # max % traffic to canary before promotion
        stepWeight: 10        # traffic increment per step
        progressDeadlineSeconds: 120
      metrics:
        successRateThreshold: 99    # lower to relax the success-rate gate
        latencyP99ThresholdMs: 500  # adjust the p99 latency limit (ms)
      loadTest:
        enabled: true
        smokePath: "/health/live"
        path: "/"
        smokeTimeout: "1m"
        timeout: "5m"
```

## Adding a Custom Metric Gate

Replace the placeholder query in `deploy/components/flagger/metric-templates.yaml`:

```yaml
# Example: error rate from your app's own Prometheus counter
query: |
  sum(rate(http_requests_total{service="{{ crate_name }}",status=~"5.."}[{% raw %}{{ interval }}{% endraw %}]))
  / sum(rate(http_requests_total{service="{{ crate_name }}"}[{% raw %}{{ interval }}{% endraw %}]))

# Example: app-measured p99 latency (seconds) for one route template
# query: |
#   histogram_quantile(0.99,
#     sum by (le) (rate(http_request_duration_seconds_bucket{service="{{ crate_name }}",route="/health/live"}[{% raw %}{{ interval }}{% endraw %}]))
#   )
```

The variables `{% raw %}{{ target }}{% endraw %}`, `{% raw %}{{ namespace }}{% endraw %}`, and `{% raw %}{{ interval }}{% endraw %}` are substituted
by Flagger at runtime. `{% raw %}{{ target }}{% endraw %}` is the Knative service name.
The app metrics carry the global `service` label (`{{ crate_name }}`) and the
bounded `route` template label, so per-route latency gates stay low-cardinality.

To remove the custom metric gate entirely, delete the `MetricTemplate`
resource from `deploy/components/flagger/kustomization.yaml` and remove the
Canary postRenderer block in `deploy/base/helmrelease.yaml` (or remove the
MetricTemplate reference and edit the postRenderer patch list).

## Adding Notifications

Add a Flagger `notification` webhook by appending a postRenderer patch on the
chart-rendered Canary (or extend the existing custom-metric postRenderer
patch list) in `deploy/base/helmrelease.yaml`. Flagger supports Slack, Microsoft
Teams, PagerDuty, Discord, and generic webhooks. See the
[Flagger alerting docs](https://docs.flagger.app/usage/alerting).

## Cross-Namespace Considerations

The generated k6 scripts target the Knative Service under canary control via
its full cluster-local FQDN:

```
<service>.<target_namespace>.svc.cluster.local
```

The postRenderer renders the project name and `target_namespace` into both
scripts (the chart's default `<service>-canary` host does not exist for the
Knative provider) and assumes the standard `cluster.local` domain; custom
`global.clusterDomain` values are not wired yet (see issue #192). The
load-test webhook URL is derived from
`flagger.loadTester.namespace` and `flagger.loadTester.serviceName`,
independently of the app namespace.
