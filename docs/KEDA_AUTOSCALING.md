# Kafka Consumer Autoscaling with KEDA

This project was generated with `feature_keda=true`. It scales Knative
`KafkaSource` consumers on consumer-group lag using **Knative Eventing's
first-class KEDA path** (`controller-autoscaler-keda` in the
`config-kafka-features` ConfigMap), not the experimental standalone
`knative-extensions/eventing-autoscaler-keda` controller.

> Knative documents this integration as **Alpha**. Validate it in staging
> before relying on it for production traffic.

## What gets rendered

| Object | Location | Purpose |
| --- | --- | --- |
| KEDA operator HelmRelease + HelmRepository + namespace `keda` | `deploy/infrastructure/keda/` | Cluster-wide KEDA install (chart `keda` 2.21.2) |
| `config-kafka-features` patch | `deploy/infrastructure/keda/configmap.yaml` | Sets `controller-autoscaler-keda: "enabled"` in `knative-eventing` |
| Flux `Kustomization` `keda` | `deploy/flux/keda-kustomization.yaml` | Applies the KEDA install + feature flag; registered in `deploy/flux/config/<env>/kustomization.yaml` |
| KafkaSource annotations | `deploy/base/helmrelease.yaml` (`kafka.sources.<topic>.annotations`) | Sets `min-scale`, `max-scale`, and `lag-threshold` on the main KafkaSource |
{% if env_local %}| Local install script | `scripts/dev/install-keda.sh` | Kind helper (`make dev-keda`); also called by `make local-up` |{% endif %}

The app Flux Kustomizations (`deploy/flux/kustomization-<env>.yaml`) declare
`dependsOn: [keda]` so the KEDA CRDs and feature flag exist before the
KafkaSource is applied.

## Generate-time prompts

| Placeholder | Default | Meaning |
| --- | --- | --- |
| `feature_keda` | `false` | Render KEDA install, feature flag, and KafkaSource annotations |
| `keda_min_scale` | `1` | Minimum consumer replicas (`autoscaling.eventing.knative.dev/min-scale`) |
| `keda_max_scale` | `10` | Maximum consumer replicas (`autoscaling.eventing.knative.dev/max-scale`) |
| `keda_lag_threshold` | `100` | Lag per replica before scaling up (`autoscaling.eventing.knative.dev/lag-threshold`) |

The values are rendered as strings under
`kafka.sources.<kafka_topic>.annotations` and surface on the generated
`KafkaSource` metadata. The chart's schema requires string values.

When KEDA autoscaling is enabled, Knative ignores the KafkaSource `consumers`
field and lets KEDA set the ConsumerGroup replica count. Keep
`keda_max_scale` at or below the topic's partition count; extra consumers
cannot consume more partitions and only add idle replicas.

## Rebalancing and cold-start caveat

**Keep the default `keda_min_scale = "1"` for latency-sensitive consumers.**
A Kafka consumer group rebalances partitions whenever a consumer joins or
leaves. Scaling to zero (`keda_min_scale = "0"`) saves idle capacity, but the
first event after idle must cold-start a consumer and wait for the consumer
group rebalance before processing begins. That can add seconds of latency and
temporarily stall delivery. With `min-scale: "1"`, one consumer stays warm and
there is no cold-start rebalance; additional replicas can still join and leave
under load.

If you set `min-scale: "0"`, expect cold-start delay and possible duplicate
deliveries during rebalances. Handlers should remain idempotent. You can also
tune `autoscaling.eventing.knative.dev/polling-interval`,
`autoscaling.eventing.knative.dev/cooldown-period`, and
`autoscaling.eventing.knative.dev/activation-lag-threshold` by adding them to
`kafka.sources.<topic>.annotations` in the HelmRelease; the defaults come from
Knative's `config-kafka-autoscaler` ConfigMap.

## Prerequisites

{% if env_local %}
Kind installs everything listed here through `make local-up` (or
`make dev-keda` on an existing local cluster).
{% endif %}

- Knative Eventing core and the Knative Eventing Kafka controller/source data
  plane in `knative-eventing` (this creates `config-kafka-features`).
- KEDA installed cluster-wide. Flux installs the pinned chart from
  `deploy/infrastructure/keda`; for manual clusters, install
  [KEDA](https://keda.sh/docs/latest/deploy/) before enabling the feature flag.
- The `controller-autoscaler-keda` entry in `config-kafka-features` set to
  `enabled`. The generated `configmap.yaml` does this through Flux server-side
  apply, so only that key is owned by the manifest.

## Verify

```bash
# Feature flag and KEDA operator
kubectl -n knative-eventing get configmap config-kafka-features \
  -o jsonpath='{.data.controller-autoscaler-keda}{"\n"}'
kubectl -n keda get deployments
kubectl -n keda logs deployment/keda-operator --tail=50

# KafkaSource annotations rendered from the generation values
kubectl -n {{ target_namespace }} get kafkasource \
  -o jsonpath='{range .items[*]}{.metadata.name}{": "}{.metadata.annotations}{"\n"}{end}'

# KEDA ScaledObject created by the eventing-kafka controller
kubectl -n {{ target_namespace }} get scaledobjects.keda.sh
kubectl -n {{ target_namespace }} get consumergroups.internal.kafka.eventing.knative.dev
```

Expected annotations on the main KafkaSource:

```yaml
metadata:
  annotations:
    autoscaling.eventing.knative.dev/min-scale: "{{ keda_min_scale }}"
    autoscaling.eventing.knative.dev/max-scale: "{{ keda_max_scale }}"
    autoscaling.eventing.knative.dev/lag-threshold: "{{ keda_lag_threshold }}"
```

Watch scaling under lag:

```bash
# Produce events, then watch the ConsumerGroup replicas follow lag:
# 1 -> max-scale while lag exceeds the threshold, then back to min-scale
# after the cooldown period with no lag.
kubectl -n {{ target_namespace }} get consumergroups.internal.kafka.eventing.knative.dev \
  -o custom-columns=NAME:.metadata.name,SPEC:.spec.replicas,READY:.status.replicas --watch
```

Disable autoscaling for one KafkaSource without uninstalling KEDA by adding
`autoscaling.eventing.knative.dev/class: "disabled"` to its metadata
annotations.
