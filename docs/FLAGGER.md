# Flagger Canary Release Promotion

This project uses [Flagger](https://flagger.app) for automated canary release promotion
with Knative Serving. When a new image is deployed, Flagger gradually shifts traffic to
the new revision while evaluating metric gates and running load tests. If any gate
fails, the rollout is automatically rolled back.

## Prerequisites

1. **Flagger operator + loadtester** installed cluster-wide (see
   [Installing the Flagger Operator](#installing-the-flagger-operator)).

2. **A Prometheus reachable from Flagger in every environment that runs canaries.**
   Without it, every metric gate check fails and — after `threshold` (5) consecutive
   failures — Flagger rolls back and halts rollouts (safe, but no new revision is
   ever promoted).

   The gate address is configured **per environment** at generation time:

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
   truth; the fallback address in `metric-templates.yaml` is overridden by it.

3. **Prometheus must scrape the Kourier gateway.** Flagger's builtin Knative
   gates query the gateway's Envoy stats, which it exposes under `prometheus.io/*`
   annotations (port 9000, path `/stats/prometheus`). The dev observability stack
   ships an annotation-based scrape job for this; any Prometheus scraping those
   annotations works.

## How It Works

```
New image pushed
  → Flux ImageUpdateAutomation updates the image tag in deploy/base/helmrelease.yaml
  → Flux reconciles → Knative creates new revision
  → Flagger detects new revision → starts canary analysis

  Step 0 — Smoke test (pre-rollout):
    → hey hits /health/live on the service for 10s
    → Non-zero exit? → Abort immediately, no traffic shifted

  Step 1..N — Load test + metric gates (rollout, every 1 minute):
    → hey generates traffic (Flagger applies the analysis weights)
    → Prometheus gates checked: success rate ≥ {{ canary_success_rate_threshold }}%,
      p99 latency ≤ {{ canary_latency_threshold_ms }}ms
    → All pass? → Advance traffic by 10% (10% → 20% → ... → 50%)
    → Any fail 5× in a row? → Rollback to previous revision

  Final step — Promotion:
    → Traffic at 50% with no failures → shift 100% to new revision
    → Retire the previous primary revision
```

No service mesh is required. Flagger uses Knative's native
`spec.traffic` revision-based traffic splitting.

## Load Testing

The canary analysis uses [hey](https://github.com/rakyll/hey) — bundled in the
stock `flagger-loadtester` image — to generate traffic via webhook commands.
No script ConfigMap is mounted.

### Webhook commands

| Webhook | Stage | Command |
|---------|-------|---------|
| smoke-test | pre-rollout | `hey -z 10s -q 5 -c 2 http://<service>.<ns>.svc.cluster.local/health/live` |
| load-test | rollout | `hey -z 1m -q 5 -c 2 http://<service>.<ns>.svc.cluster.local/` |

### Two-stage webhook workflow

**Stage 1 — `pre-rollout` smoke test:**
Runs before any traffic is shifted. Verifies the service is reachable over the
cluster-local FQDN; a failure aborts the entire rollout before any real users
see the new version.

**Stage 2 — `rollout` load test:**
Runs on every analysis interval. Traffic goes through the Knative Service Flagger
controls, so it lands on the canary/primary revisions per the current weights —
which is what the Kourier gateway Envoy stats (the builtin metric gates) observe.
If the hey run fails, Flagger counts it as a failed check.

### Customizing the load test

Edit the `cmd` entries in `deploy/components/flagger/canary.yaml` (duration,
concurrency, rate, paths). To use k6 or another tool, build a custom loadtester
image — the stock image ships hey, wrk, and ghz, but not k6.

## Metric Gates

Each 1-minute analysis step must pass all Prometheus metric gates:

| Gate | Threshold | Query source |
|------|-----------|-------------|
| HTTP success rate | ≥ {{ canary_success_rate_threshold }}% | Builtin Flagger observer — Kourier gateway Envoy stats |
| p99 latency | ≤ {{ canary_latency_threshold_ms }}ms | Builtin Flagger observer — Envoy upstream request time |
| Custom app metric | ≥ 0 | Placeholder — fill in your own KPI |

Thresholds are defined in `deploy/components/flagger/canary.yaml`.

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
  sum by (le) (rate(http_request_duration_seconds_bucket{route="/health/live"}[5m]))
)
```

Use the custom gate's `thresholdRange.max` to enforce the threshold (Flagger
substitutes `{% raw %}{{ interval }}{% endraw %}` when it evaluates the template).

The custom gate uses a MetricTemplate whose provider address is patched **per
environment** in `deploy/overlays/{staging,prod}/kustomization.yaml` (JSON6902
patch targeting `kind: MetricTemplate`), so staging and prod can point at
different Prometheus instances. See [Prerequisites](#prerequisites).

MetricTemplates declare the **app namespace** explicitly (the overlays do not
use a global namespace transformer), and the `templateRef` in `canary.yaml`
intentionally omits `namespace` — Flagger resolves namespace-less templateRefs
against the Canary's own namespace. Do not re-add `namespace: flagger-system`:
the templates do not live there, and Flagger resolves explicit namespaces
strictly (no fallback).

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
kubectl rollout status deploy/flagger-loadtester -n flagger-system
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
kubectl logs -n flagger-system deploy/flagger-loadtester -f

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

Edit `deploy/components/flagger/canary.yaml`:

```yaml
analysis:
  interval: 1m          # how often to evaluate metrics and run the load test
  threshold: 5          # consecutive failures before rollback
  maxWeight: 50         # max % traffic to canary before promotion
  stepWeight: 10        # traffic increment per step
  metrics:
    - name: request-success-rate
      thresholdRange:
        min: 99         # change this to lower the success rate requirement
    - name: request-duration
      thresholdRange:
        max: 500        # change this to adjust the p99 latency limit (ms)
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

To remove the custom metric gate entirely, delete the third entry from the `metrics:`
list in `canary.yaml` and delete the `custom-metric` MetricTemplate from
`metric-templates.yaml`.

## Adding Notifications

Uncomment the `notify-promotion` webhook in `canary.yaml` to trigger alerts on
promotion. Flagger supports Slack, Microsoft Teams, PagerDuty, Discord, and generic
webhooks. See the [Flagger alerting docs](https://docs.flagger.app/usage/alerting).

## Cross-Namespace Considerations

The `flagger-loadtester` runs in `flagger-system`. The load test targets the
Knative Service under canary control via its full cluster-local FQDN:

```
<service>.<target_namespace>.svc.cluster.local
```

For the Knative provider, Flagger shifts analysis weights on that service, so
hey traffic reaches the canary/primary revisions per the current weights.

If your staging and production overlays use different namespaces (e.g. `staging` and
`production`), you'll need to patch the webhook `cmd` per overlay:

```yaml
{% if env_staging %}
# deploy/overlays/staging/canary-patch.yaml
{% endif %}
- op: replace
  path: /spec/analysis/webhooks/1/metadata/cmd
  value: "hey -z 1m -q 5 -c 2 http://<service>.<namespace>.svc.cluster.local/"
```

Alternatively, update the `target_namespace` variable at generation time if you use
a single namespace across all environments.
