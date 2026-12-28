{% assign kafka_source_topic_effective = kafka_source_topic | default: "" %}
{% if kafka_source_topic_effective == "" %}{% assign kafka_source_topic_effective = kafka_topic %}{% endif %}
{% assign kafka_source_key = kafka_source_topic_effective | downcase | replace: ".", "-" | replace: "_", "-" %}
{% assign kafka_publish_topic_effective = kafka_publish_topic | default: "" %}
{% if kafka_publish_topic_effective == "" %}{% assign kafka_publish_topic_effective = kafka_topic %}{% endif %}
# Kafka Event Source Integration

This guide explains how to use Apache Kafka event sources with your Knative service.

{% if event_source_kafka %}
## Quick Start

1. **Start development environment** (includes Kafka):
   ```bash
{% if env_local %}
   make local-up
{% endif %}
   ```

2. **Send a test event**:
   ```bash
   make kafka-send-event
   ```

3. **View logs**:
   ```bash
{% if env_local %}
   make dev-logs
{% endif %}
   ```

## Configuration

- **Source Topic (KafkaSource)**: `{{ kafka_source_topic_effective }}`
{% if feature_kafka %}
- **Publish Topic (event publisher)**: `{{ kafka_publish_topic_effective }}`
{% endif %}
- **Consumer Group**: `{{ kafka_consumer_group }}`
- **Topic controls**: `kafka_source_topic` controls the consumer path (the
  Knative `KafkaSource`), while `kafka_publish_topic` controls the publisher.
  Both fall back to the shared `kafka_topic` when empty. Use distinct values to
  keep the service from consuming its own published events; if they are the
  same, route or filter consumed CloudEvents by `type`.
{% if kafka_managed_cluster %}
- **Managed Bootstrap Servers (derived)**: `{{ project_name | replace: '_', '-' }}-kafka.<namespace>.svc.cluster.local:9093`
- **App publisher URL**: `{{ project_name | replace: '_', '-' }}-kafka:9093`
{% else %}
- **Local Bootstrap Servers**: `kafka.kafka.svc.cluster.local:9092`
{% endif %}
{% else %}
## Configuration

When you generate this template with Kafka enabled, you'll configure:
- **Topic**: Your choice (default: "events")
- **Consumer Group**: Your choice (default: "<project-name>-consumers")
- **Bootstrap Servers**: Different per environment
  - **Dev**: `kafka.kafka.svc.cluster.local:9092` (local Kafka)
  - **Staging**: User-configured external Kafka
  - **Production**: User-configured external Kafka
{% endif %}

---

## Overview

This service integrates with Apache Kafka using Knative's **KafkaSource** event source. KafkaSource consumes messages from Kafka topics and automatically converts them to [CloudEvents](https://cloudevents.io/) before delivering them to your service.

{% if kafka_managed_cluster %}
**Architecture (managed mode):**
```
Kafka Topic → KafkaSource → Kafka Broker → Trigger → Knative Service
                  ↓ (on failure)
             Dead Letter Queue
```
{% else %}
**Architecture:**
```
Kafka Topic → KafkaSource → CloudEvent → Knative Service
                  ↓ (on failure)
             Dead Letter Queue
```
{% endif %}

### Topic-Per-Source Pattern

This template uses a **one KafkaSource per topic** pattern:
- Each topic gets its own KafkaSource CRD
- Independent consumer groups per topic
- Separate scaling and delivery policies
- Easier monitoring and debugging

To subscribe to multiple topics, create additional KafkaSource YAML files (see [Subscribing to Multiple Kafka Topics](#subscribing-to-multiple-kafka-topics)).

{% if feature_keda %}
### KEDA Consumer Autoscaling

This project enables KEDA lag-based autoscaling for the main KafkaSource using
Knative Eventing's first-class path (`controller-autoscaler-keda: enabled` in
`config-kafka-features` and `autoscaling.eventing.knative.dev/*` annotations on
the KafkaSource). Flux installs KEDA cluster-wide from
`deploy/infrastructure/keda`{% if env_local %}; `make local-up` installs it with
`scripts/dev/install-keda.sh` (or `make dev-keda` on an existing local cluster){% endif %}.

The generated KafkaSource carries:

```yaml
annotations:
  autoscaling.eventing.knative.dev/min-scale: "{{ keda_min_scale }}"
  autoscaling.eventing.knative.dev/max-scale: "{{ keda_max_scale }}"
  autoscaling.eventing.knative.dev/lag-threshold: "{{ keda_lag_threshold }}"
```

Keep the default `min-scale: "1"` unless you accept cold-start consumer-group
rebalancing: scaling to zero forces a rebalance when the first event arrives.
See [KEDA_AUTOSCALING.md](./KEDA_AUTOSCALING.md) for the rebalance caveat,
tuning, and verification commands.
{% endif %}

{% if kafka_managed_cluster %}
---

## Managed Kafka Cluster (opt-in)

This project was generated with `kafka_managed_cluster=true` and
`kafka_managed_provider={{ kafka_managed_provider }}`. Instead of using an
external Kafka cluster, the app chart deploys and manages Kafka in the
application namespace.

### What gets rendered

- **{{ kafka_managed_provider }}** cluster `<project>-kafka` (1 replica, 10Gi on
  the `{{ kafka_storage_class }}` StorageClass, no TLS/SASL) plus the source
  **Topic** (`{{ kafka_source_topic_effective }}`){% if feature_kafka %} and the
  publish **Topic** (`{{ kafka_publish_topic_effective }}`, declared under
  `kafka.topics` so the managed user gets `Write`/`Describe` ACLs){% endif %}.
  Set `kafka_storage_class` at generation time; leave it empty to use the
  cluster's default StorageClass.
- **Knative Kafka Broker** `<project>-kafka-broker` with its ConfigMap
  `<project>-kafka-broker-config`.
- **Trigger** `<project>-{{ kafka_source_key }}-trigger` that routes Broker events to
  the `app` Knative Service.
- **KafkaSource** `<project>-{{ kafka_source_key }}-kafka-source` that consumes the
  source topic and sinks to the Broker.

The chart derives the bootstrap automatically. The KafkaSource and Broker
config do not set `bootstrapServers`, and the KafkaSource does not set `sink` —
the Broker is the sink and the Trigger routes events to the app.

{% if kafka_managed_provider == "strimzi" %}
The Strimzi bootstrap Service is
`<project>-kafka-kafka-bootstrap.<namespace>.svc.cluster.local:9092`, and the
app receives `APP__KAFKA__BROKER_URL=<project>-kafka-kafka-bootstrap:9092`.
{% else %}
The Redpanda bootstrap Service is
`<project>-kafka.<namespace>.svc.cluster.local:9093`, and the app receives
`APP__KAFKA__BROKER_URL=<project>-kafka:9093`.
{% endif %}

**Flow:** `Kafka topic -> KafkaSource -> Broker -> Trigger -> app Knative Service`

### Prerequisites

1. The operator for `{{ kafka_managed_provider }}` is installed.
2. **Knative Kafka Broker/controller** installed (Eventing core + Kafka broker
   and source data planes).
{% if kafka_managed_provider == "redpanda" %}
3. **Kyverno exception** when Kyverno runs with a privileged-container policy.
   The Redpanda operator always injects a privileged `tuning` init container.
   The generated `deploy/kyverno/policyexception.yaml` exempts the managed
   cluster. Apply it **separately, outside the namespaced overlay**:

   ```bash
   kubectl apply -f deploy/kyverno/policyexception.yaml
   ```

   The exception **must live in Kyverno's configured exception namespace**
   (the reference cluster sets `--exceptionNamespace=kyverno-system`), not the
   application namespace. Adjust `metadata.namespace` if your install differs.
{% endif %}
4. **Healthy operators before the first reconcile.** The HelmRelease cannot
   finish until both the `{{ kafka_managed_provider }}` operator and the Knative
   Kafka webhook are Ready:

   ```bash
   # Operator namespace depends on how it was installed.
   {% if kafka_managed_provider == "redpanda" %}
   kubectl get pods -n redpanda-system        # or -n redpanda / -n redpanda-operator
   {% else %}
   kubectl get pods -n strimzi-system
   {% endif %}

   # Knative Kafka webhook + controller (always knative-eventing)
   kubectl get pods -n knative-eventing -l app=kafka-webhook-eventing
   kubectl logs -n knative-eventing -l app=kafka-webhook-eventing --tail=100
   kubectl get validatingwebhookconfigurations | grep kafka.eventing
   ```

   A `kafka-webhook-eventing` pod that crash-loops — for example because it was
   scheduled onto a node with probe or network trouble — blocks Broker, Trigger,
   and KafkaSource creation even when the Kafka cluster itself is healthy. Look
   for failing calls to `defaulting.webhook.kafka.eventing.knative.dev` /
   `validation.webhook.kafka.eventing.knative.dev`, then reschedule the pod
   (node affinity/anti-affinity) or repair the node before retrying.

### Cold start and Helm timeout

The first managed-Kafka install creates the Kafka cluster, its Topic, the
Knative Broker and Trigger, the KafkaSource, and the Knative Service. On a cold
cluster this can exceed Helm's default 5-minute timeout, especially while the
first application image is still being pushed. Generated managed-Kafka
HelmReleases therefore set:

```yaml
spec:
  install:
    timeout: 10m
  upgrade:
    timeout: 10m
```

A timeout does not by itself mean the resources are broken: check
`kubectl describe helmrelease <project> -n <namespace>` and the operator/webhook
pods above before retrying. Non-managed projects keep Helm's default.

### Environment overlays

{% if env_dev or env_local %}
- `deploy/overlays/dev`, `staging`, and `prod` keep the managed cluster/Broker
{% endif %}
  and do not patch an external `bootstrapServers`.
{% if env_local %}
- `deploy/dev/app-overlay` is the **Kind fallback**: Kind has no Redpanda/Strimzi
{% endif %}
  operator or Kafka Broker, so it removes `kafka.cluster`, `kafka.broker`, and
  `kafka.triggers`, restores the KafkaSource `bootstrapServers` to
  `kafka.kafka.svc.cluster.local:9092`, sets `sink: app`, and appends the local
{% if env_local %}
  `APP__KAFKA__BROKER_URL`. `make local-up` therefore uses the local Kafka
{% endif %}
{% if env_local %}
  StatefulSet from `deploy/dev/infrastructure/kafka.yaml`.
{% endif %}

{% if feature_s3 and feature_bucket_notifications %}
### Bucket notifications

Ceph RGW object events are routed through the chart-managed Kafka cluster, one
independent queue per selected event. `ksvc` 2.7.0 renders the whole pipeline —
`CephBucketTopic`, `CephBucketNotification`, Kafka `Topic`/`KafkaTopic`, and
one `KafkaSource` per event that **sinks directly to the app service** (no
Broker hop or filtered Trigger):

```
S3 event -> CephBucketNotification -> <topic>
  -> KafkaSource <release>-s3-app-data-<event>-kafka-source -> services.app
```

{% for event in bucket_notification_events %}
{% assign event_name = event | strip %}
- `{{ event_name }}`:
  topic `{% if bucket_notification_topic_prefix != "" %}{{ bucket_notification_topic_prefix }}-{{ event_name }}{% else %}{{ project_name | replace: "_", "-" }}-app-data-{{ event_name }}{% endif %}`,
  source `{{ project_name | replace: "_", "-" }}-s3-app-data-{{ event_name }}-kafka-source`
  (DLQ `{{ project_name | replace: "_", "-" }}-s3-app-data-{{ event_name }}-dlq` when enabled).
{% endfor %}

The generated overlay values use the chart's per-event API:
`objectBuckets.<bucket>.notifications.events.<event>` with `enabled`, required
`sink` (`app`), optional `prefix`/`suffix` filters, `partitions`, `consumers`,
`topicName`/`topicNameTemplate`, `delivery`, and `dlq`. Shared auth/TLS
defaults (`mechanism`, `userSecretRef`, `passwordSecretRef`, `useSSL`,
`disableVerifySSL`) go under `notifications` and can be overridden per event.
Partition counts are applied natively to each chart-rendered topic CR; there
is no notification partition postRenderer. The main
`{{ kafka_source_topic_effective }}` source topic, chart-managed publish topic,
and notification topics are chart-owned (`kafka.cluster.topics.create: true`,
broker autocreation disabled); `kafka.cluster.topics.create=false` is supported
when the topics and ACLs already exist or provider auto-create is allowed.

**Breaking migration (`ksvc` 2.0.0 → 2.7.0):**

- Every enabled notification **requires** `sink`.
- Install Knative Eventing core and the Knative Eventing Kafka `KafkaSource`
  CRD/controller in addition to Rook's notification CRDs.
- Remove any manual notification `KafkaSource` and Broker `Trigger` for the
  same topic — the chart generates one source per event, and leftovers cause
  duplicate delivery.

Prerequisites:

- Rook Ceph with a `CephObjectStore` named `{{ ceph_object_store_name }}` in
  `{{ ceph_object_store_namespace }}`, plus the Rook
  `CephBucketTopic`/`CephBucketNotification` CRDs. Rook >= 1.18 is required for
  `userSecretRef`/`passwordSecretRef` (>= 1.17 for `mechanism`).
- Knative Eventing core plus the Knative Eventing Kafka controller and source
  data plane (`KafkaSource`). `scripts/dev/install-knative-kafka.sh` installs
  them for local development.
- Only a chart-managed Kafka cluster (`kafka.cluster.enabled: true`) is
  supported. For authenticated notifications set `kafka.cluster.auth.type:
  scram`; Redpanda also needs `kafka.cluster.redpanda.sasl.secretRef` (a
  superuser Secret in `users.txt` format), while Strimzi creates its managed
  `KafkaUser`. A SCRAM/TLS managed cluster with the Knative Kafka Broker
  enabled must set `kafka.broker.config.authSecretName` to an existing broker
  auth Secret.
- Mechanism defaults to `SCRAM-SHA-512`. Strimzi listeners only accept
  `SCRAM-SHA-512`; custom mechanisms (`PLAIN`, `SCRAM-SHA-256`) require
  Redpanda plus custom user/password Secret references.
- `useSSL` defaults to `kafka.cluster.tls.enabled`. When TLS is enabled,
  `disableVerifySSL` defaults to `true` because Rook has no Kafka CA
  reference; set it to `false` only when RGW trusts the Kafka CA. With
  `useSSL: false`, Rook requires `rgw_allow_notification_secrets_in_cleartext=true`
  on RGW.
- The authenticated/TLS path is marked **Experimental**.

Each KafkaSource DLQ sets `dlq.env: []` because Knative >= 1.23 rejects the
chart default `POD_NAME`/`POD_NAMESPACE` `fieldRef` entries; disabling a DLQ
renders no DLQ Service. For queue lag and broker health, use the stock
provider dashboards: Strimzi's JMX metrics ConfigMap plus Kafka Exporter, or
Redpanda's `monitoring.enabled` and consumer-group metrics. The app dashboard
adds consumed-events per queue from
`bucket_notifications_received_total{event_type,topic}`.

{% if env_local %}
Kind does not run Rook/RGW or the managed Kafka operator, so `make local-up`
does not exercise this path. `deploy/dev/app-overlay` clears `objectBuckets`,
which removes the claims and every chart-rendered notification source.
{% endif %}
{% endif %}

### Chart support

Managed Kafka and bucket-notification wiring require the pinned `ksvc` 2.7.0
chart (the template ships `deploy/chart/Chart.yaml` / `Chart.lock` at 2.7.0).
Notification wiring requires `ksvc >= 1.2.1`, chart-managed publish topics
(`kafka.topics`) require `ksvc >= 2.3.0`, and per-source KafkaSource
`annotations` (used by KEDA autoscaling) require `ksvc >= 2.6.0`. Per-event
`notifications.events.<event>` partitions are native; no notification partition
postRenderer is generated.
{% endif %}

---

## Prerequisites

### Knative Eventing Kafka Controller

**Local Development (Kind):**
{% if env_local %}
The Kafka controller is automatically installed when you run `make local-up`. It includes:
{% endif %}
- Knative Eventing core
- Kafka source controller
- Kafka source data plane

**Manual Installation:**
If setting up on an existing cluster:
```bash
KNATIVE_VERSION="1.20.1"

# Install Knative Eventing
kubectl apply -f https://github.com/knative/eventing/releases/download/knative-v${KNATIVE_VERSION}/eventing-crds.yaml
kubectl apply -f https://github.com/knative/eventing/releases/download/knative-v${KNATIVE_VERSION}/eventing-core.yaml

# Install Kafka Source
kubectl apply -f https://github.com/knative-extensions/eventing-kafka-broker/releases/download/knative-v${KNATIVE_VERSION}/eventing-kafka-controller.yaml
kubectl apply -f https://github.com/knative-extensions/eventing-kafka-broker/releases/download/knative-v${KNATIVE_VERSION}/eventing-kafka-source.yaml
```

**Official Documentation:**
- [Knative Eventing](https://knative.dev/docs/eventing/)
- [Kafka Source Documentation](https://knative.dev/docs/eventing/sources/kafka-source/)
- [Installing Kafka for Knative](https://knative.dev/docs/install/eventing/kafka-install/)

---

## Local Development

### Kafka Cluster Configuration

{% if env_local %}
**Automatically deployed with `make local-up`:**
{% endif %}
- **Namespace**: `kafka`
- **Bootstrap servers**: `kafka.kafka.svc.cluster.local:9092`
{% if event_source_kafka %}
- **Topic**: `{{ kafka_source_topic_effective }}`
{% endif %}
- **Partitions**: 3
- **Replication**: 1 (single node)

### KafkaSource Configuration

**Consumer Group**: `<project-name>-consumers`
**Consumers**: 3 (matches topic partitions for optimal throughput)
**Initial Offset**: `latest` (only new messages after startup)

---

## Sending Events to Kafka

### Quick Test Script

```bash
# Send a test event
make kafka-send-event

# Send custom message
{% if env_local %}
./scripts/dev/send-kafka-event.sh events "My custom message"
{% endif %}
```

### Manual Event Production

**Using kubectl exec:**
```bash
# Structured CloudEvent (recommended)
kubectl -n kafka exec -i kafka-0 -- kafka-console-producer \
  --bootstrap-server localhost:9092 \
  --topic events <<EOF
{
  "specversion": "1.0",
  "type": "com.example.user.created",
  "source": "/api/users",
  "id": "event-$(uuidgen)",
  "time": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "datacontenttype": "application/json",
  "data": {
    "userId": "12345",
    "email": "user@example.com"
  }
}
EOF
```

### CloudEvent Format Requirements

KafkaSource converts Kafka messages to CloudEvents automatically. Your message must include:

| Field | Required | Type | Description |
|--------|-----------|-------|-------------|
| `specversion` | ✅ Yes | string | CloudEvents spec version (use "1.0") |
| `type` | ✅ Yes | string | Event type (e.g., "com.example.order.created") |
| `source` | ✅ Yes | string | Event origin (e.g., "/api/orders") |
| `id` | ✅ Yes | string | Unique event identifier |
| `time` | ❌ Optional | string | ISO 8601 timestamp |
| `datacontenttype` | ❌ Optional | string | Content type of data field |
| `data` | ✅ Yes | object | Your event payload |

**Example:**
```json
{
  "specversion": "1.0",
  "type": "com.example.order.placed",
  "source": "/api/orders",
  "id": "order-12345",
  "time": "2025-12-25T12:00:00Z",
  "datacontenttype": "application/json",
  "data": {
    "orderId": "12345",
    "amount": 99.99,
    "items": [
      { "productId": "prod-1", "quantity": 2 }
    ]
  }
}
```

---

## Event Type Routing

Your service receives all events at the root `/` endpoint. You can route by event type using the `ce-type` header.

### Basic Pattern

**Example in `src/handlers/events.rs`:**
```rust
use axum::{
    extract::TypedHeader,
    http::StatusCode,
    response::IntoResponse,
    Json,
};
use axum_cloudevents::{headers::CeType, CloudEvent};
use serde::{Deserialize, Serialize};

// Define event types
#[derive(Debug, Deserialize)]
pub struct UserCreated {
    pub user_id: String,
    pub email: String,
}

#[derive(Debug, Deserialize)]
pub struct OrderPlaced {
    pub order_id: String,
    pub amount: f64,
}

// Route by event type
pub async fn handle_event(
    TypedHeader(ce_type): TypedHeader<CeType>,
    body: String,
) -> Result<impl IntoResponse, AppError> {
    match ce_type.as_str() {
        "com.example.user.created" => {
            let event: CloudEvent<UserCreated> = serde_json::from_str(&body)?;
            handle_user_created(event).await
        }
        "com.example.order.placed" => {
            let event: CloudEvent<OrderPlaced> = serde_json::from_str(&body)?;
            handle_order_placed(event).await
        }
        _ => {
            tracing::warn!(event_type = %ce_type, "Unknown event type");
            Err(AppError::UnknownEventType(ce_type.to_string()))
        }
    }
}

async fn handle_user_created(event: CloudEvent<UserCreated>) -> Result<Json<Response>, AppError> {
    tracing::info!(
        user_id = %event.data.user_id,
        email = %event.data.email,
        "Processing user created event"
    );
    
    // Your business logic here
    
    Ok(Json(Response { success: true }))
}

async fn handle_order_placed(event: CloudEvent<OrderPlaced>) -> Result<Json<Response>, AppError> {
    tracing::info!(
        order_id = %event.data.order_id,
        amount = %event.data.amount,
        "Processing order placed event"
    );
    
    // Your business logic here
    
    Ok(Json(Response { success: true }))
}
```

### Advanced: Type Registry

For complex applications, consider creating a type registry:

```rust
pub enum EventPayload {
    UserCreated(UserCreated),
    OrderPlaced(OrderPlaced),
    PaymentProcessed(PaymentProcessed),
}

pub fn parse_event(ce_type: &str, body: &str) -> Result<EventPayload, AppError> {
    match ce_type {
        "com.example.user.created" => {
            let data: UserCreated = serde_json::from_str(body)?;
            Ok(EventPayload::UserCreated(data))
        }
        "com.example.order.placed" => {
            let data: OrderPlaced = serde_json::from_str(body)?;
            Ok(EventPayload::OrderPlaced(data))
        }
        _ => Err(AppError::UnknownEventType(ce_type.to_string()))
    }
}
```

---

## Subscribing to Multiple Kafka Topics

The template generates **one KafkaSource for one topic**. To subscribe to additional topics:

### 1. Model the additional source

The chart renders one KafkaSource per `kafka.sources` entry. The equivalent
manifest for an `orders` source looks like this (the chart fills in the sink and
DLQ service names from the values):
```yaml
apiVersion: sources.knative.dev/v1beta1
kind: KafkaSource
metadata:
  name: <project-name>-kafka-source-orders
  namespace: <your-namespace>
spec:
  consumerGroup: <project-name>-orders-consumers
  consumers: 3
  bootstrapServers:
  - kafka.kafka.svc.cluster.local:9092
  topics:
  - orders  # Different topic
  sink:
    ref:
      apiVersion: serving.knative.dev/v1
      kind: Service
      name: {{ project_name | replace: "_", "-" }}  # Same service
  delivery:
    retry: 5
    backoffPolicy: exponential
    backoffDelay: PT1S
    deadLetterSink:
      ref:
        apiVersion: serving.knative.dev/v1
        kind: Service
        name: <project-name>-dlq
  initialOffset: latest
```

### 2. Add the source to the HelmRelease values

KafkaSources are rendered by the chart, not applied as raw manifests. Add a
second entry under `spec.values.kafka.sources` in `deploy/base/helmrelease.yaml`
and point `sink` at the named `services` key (`app`). Flux renders it on the next
reconcile — there is no kustomization resource to add.

```yaml
spec:
  values:
    kafka:
      sources:
        orders:
          topic: "orders"
          consumerGroup: "<project-name>-orders-consumers"
          bootstrapServers:
            - "kafka.kafka.svc.cluster.local:9092"
          consumers: 3
          initialOffset: latest
          sink: "app"
          delivery:
            retry: 5
            backoffPolicy: exponential
            backoffDelay: "PT1S"
          dlq:
            enabled: true
            image:
              repository: "gcr.io/knative-releases/knative.dev/eventing/cmd/event_display"
              tag: "latest"
```

Each source gets its own `<project>-<source>-dlq` Service; the HelmRelease
postRenderer strips the `fieldRef` env list Knative >= 1.23 rejects.

### 3. Create Topic

```bash
make kafka-create-topic TOPIC=orders
```

### 4. Deploy

```bash
{% if env_dev or env_local %}
kubectl apply -k deploy/overlays/dev
{% endif %}
```

### Benefits of Topic-Per-Source

- ✅ **Independent scaling**: Each topic can have different consumer counts
- ✅ **Separate consumer groups**: No shared offset management issues
- ✅ **Different delivery policies**: Configure retries/backs-off per topic
- ✅ **Easier monitoring**: Isolate issues per topic
- ✅ **Flexible lifecycle**: Stop/start topics independently

---

## Monitoring & Debugging

### Check KafkaSource Status

```bash
make kafka-source-status

# Or directly:
kubectl get kafkasource -n default
```

**Healthy output:**
```yaml
status:
  conditions:
  - status: "True"
    type: Ready
  - status: "True"
    type: SinkProvided
  placements:
  - podName: kafka-source-dispatcher-0
    vreplicas: 3
```

### View Consumer Lag

```bash
make kafka-consumer-lag
```

**Output shows:**
- Current offset (messages processed)
- Log end offset (total messages)
- Lag (messages behind)

### List Topics

```bash
make kafka-list-topics
```

### View Logs

```bash
# Application logs
{% if env_local %}
make dev-logs
{% endif %}

# Kafka broker logs
make kafka-logs

# Dead Letter Queue logs (failed events)
make kafka-dlq-logs
```

### Common Issues

**KafkaSource not ready:**
```bash
# Check controller is running
kubectl get pods -n knative-eventing

# Check KafkaSource events
kubectl describe kafkasource <project-name>-kafka-source
```

**No events received:**
```bash
# 1. Verify Kafka topic exists
make kafka-list-topics

# 2. Check consumer group
make kafka-consumer-lag

# 3. Produce a test event
make kafka-send-event

# 4. Check service logs
{% if env_local %}
make dev-logs
{% endif %}
```

**High consumer lag:**
- Check service scaling: `kubectl get pods`
- Review service resource limits
- Consider increasing `consumers` in KafkaSource spec
- Check if service is handling events fast enough

---

## Dead Letter Queue (DLQ)

### How It Works

When your service returns an error or times out, KafkaSource retries delivery according to the `delivery` spec:

1. **Retry up to 5 times** with exponential backoff (1s, 2s, 4s, 8s, 16s)
2. If still failing, **send to Dead Letter Queue** (`<project-name>-dlq`)
3. DLQ handler logs the failed event for investigation

### View Failed Events

```bash
make kafka-dlq-logs
```

### DLQ Handler

The template uses Knative's `event_display` container as a simple DLQ handler. This is suitable for development.

**For production**, replace the DLQ handler with a custom service:

**Edit the DLQ settings under `spec.values.kafka.sources.<name>.dlq` in `deploy/base/helmrelease.yaml`:**
```yaml
spec:
  template:
    spec:
      containers:
        - name: dlq-handler
          image: <your-registry>/<your-org>/<project-name>-dlq:latest
          # Your custom DLQ handler image
```

### Custom DLQ Handler Responsibilities

Your custom DLQ handler should:
- ✅ **Log failed events**: Full event data + error reason
- ✅ **Store for review**: Save to database for manual inspection
- ✅ **Send alerts**: Notify team (Slack, PagerDuty, email)
- ✅ **Provide context**: Include retry count, original topic, error details
- ✅ **Optional: Retry**: Implement custom retry logic with different parameters

**Example DLQ handler logic:**
```rust
pub async fn handle_failed_event(event: CloudEvent<FailedEventData>) -> Result<Json<Response>, AppError> {
    // 1. Log the failure
    tracing::error!(
        event_id = %event.id(),
        original_topic = %event.extensions.get("kafkatopic"),
        retry_count = %event.extensions.get("retrycount"),
        error_message = %event.data.error,
        "Event failed delivery, sent to DLQ"
    );
    
    // 2. Store in database for review
    db::store_failed_event(&event).await?;
    
    // 3. Send alert if critical
    if event.data.is_critical {
        alerting::send_slack_alert(&event).await?;
    }
    
    Ok(Json(Response { success: true }))
}
```

---

## Production Configuration

{% if kafka_managed_cluster %}
With `kafka_managed_cluster=true` the KafkaSource bootstrap is derived from the
chart-managed Redpanda cluster, so the external `bootstrapServers` patches in
the staging/prod overlays are not rendered. Those overlays still tune
`consumers`, `initialOffset`, and delivery retries. See
[Managed Kafka Cluster (opt-in)](#managed-kafka-cluster-opt-in).
{% else %}
### External Kafka Setup

For staging/prod environments, configure external Kafka clusters via overlay patches.

{% if env_staging %}
**Staging:** the `kafka.sources` values patched in `deploy/overlays/staging/kustomization.yaml`
{% endif %}
```yaml
spec:
  bootstrapServers:
  - kafka.staging.svc.cluster.local:9092  # Your staging Kafka
  consumers: 5
  initialOffset: earliest  # Don't miss events
```

{% if env_prod %}
**Production:** the `kafka.sources` values patched in `deploy/overlays/prod/kustomization.yaml`
{% endif %}
```yaml
spec:
  bootstrapServers:
  - kafka.prod.svc.cluster.local:9092  # Your production Kafka
  consumers: 10  # Scale based on load
  initialOffset: earliest
  
  delivery:
    retry: 10  # More retries in production
    backoffPolicy: exponential
    backoffDelay: PT2S
    deadLetterSink:
      ref:
        apiVersion: serving.knative.dev/v1
        kind: Service
        name: <project-name>-dlq
```
{% endif %}

### Security (TLS/SASL)

**Add authentication to KafkaSource:**
```yaml
spec:
  net:
    tls:
      enable: true
      cert:
        secretKeyRef:
          name: kafka-tls-cert
          key: tls.crt
      key:
        secretKeyRef:
          name: kafka-tls-cert
          key: tls.key
      caCert:
        secretKeyRef:
          name: kafka-ca-cert
          key: ca.crt
    sasl:
      enable: true
      user:
        secretKeyRef:
          name: kafka-sasl-secret
          key: user
      password:
        secretKeyRef:
          name: kafka-sasl-secret
          key: password
      type:
        secretKeyRef:
          name: kafka-sasl-secret
          key: saslType  # PLAIN, SCRAM-SHA-256, SCRAM-SHA-512
```

See [Knative Kafka TLS docs](https://knative.dev/docs/eventing/sources/kafka-source/#connecting-to-a-tls-enabled-kafka-broker) for details.

---

## Best Practices

### 1. Idempotent Event Handling

Use `event.id()` as an idempotency key to prevent duplicate processing:

```rust
pub async fn handle_event(event: CloudEvent<Data>) -> Result<Json<Response>, AppError> {
    let event_id = event.id();
    
    // Check if already processed (use Redis/DB)
    if state.cache.contains(event_id).await? {
        tracing::info!(event_id = %event_id, "Event already processed, skipping");
        return Ok(Json(Response { success: true, duplicate: true }));
    }
    
    // Process event
    process_data(&event.data).await?;
    
    // Mark as processed
    state.cache.insert(event_id, true).await?;
    
    Ok(Json(Response { success: true, duplicate: false }))
}
```

### 2. Consumer Scaling

{% if feature_keda %}
This project scales consumers on lag with KEDA. Tune the
`autoscaling.eventing.knative.dev/{min-scale,max-scale,lag-threshold}`
annotations in the HelmRelease instead of editing `spec.consumers`; Knative
ignores `consumers` while KEDA autoscaling is active. Keep `min-scale` at 1 to
avoid cold-start consumer-group rebalancing, and keep `max-scale` at or below
the topic partition count (3 for the generated topic). See
[KEDA_AUTOSCALING.md](./KEDA_AUTOSCALING.md).
{% else %}
**Match consumers to partitions:**
- 3 partitions → 3 consumers (optimal)
- More consumers than partitions = idle consumers
- Fewer consumers = slower processing

**Scale based on lag:**
```bash
# Monitor lag
make kafka-consumer-lag

# If lag is high, scale up consumers
# Edit kafka-source.yaml:
spec:
  consumers: 6  # Scale up
```
{% endif %}

### 3. Error Handling

Return appropriate HTTP codes for correct retry behavior:

| HTTP Code | Behavior | Use Case |
|------------|-------------|------------|
| 200-299 | Success, commit offset | Normal processing |
| 400-499 | Permanent failure, send to DLQ | Invalid data, business rule violations |
| 500-599 | Temporary failure, retry | Service unavailable, DB timeout |

**Example:**
```rust
pub async fn handle_event(event: CloudEvent<Data>) -> Result<impl IntoResponse, AppError> {
    match validate(&event.data) {
        Err(ValidationError) => {
            // Permanent error - don't retry
            return Err(AppError::BadRequest("Invalid data".into()));
        }
        Ok(_) => {}
    }
    
    match process(&event.data).await {
        Err(TransientError) => {
            // Temporary error - will retry
            return Err(AppError::Internal("Service unavailable".into()));
        }
        Ok(result) => Ok(Json(result))
    }
}
```

### 4. Monitoring

**Key metrics to track:**
- Consumer lag (Kafka)
- Event processing latency (service)
- DLQ message count
- Retry rate
- Error rate per event type

**Prometheus queries:**
```promql
# Event processing rate (CloudEvents root route)
rate(http_requests_total{service="{{ crate_name }}",route="/"}[5m])

# Error rate
rate(http_requests_total{service="{{ crate_name }}",route="/",status=~"5.."}[5m])

# DLQ delivery rate (replace the service label with the DLQ crate/service name)
rate(http_requests_total{service="<project-name>-dlq"}[5m])

# Consumer lag (custom metric or Kafka JMX)
kafka_consumer_lag
```

### 5. Event Design

**Use structured, versioned event types:**
```
✅ com.example.v1.user.created
✅ com.example.v2.order.placed
❌ user_created
❌ order-placed
```

**Include all required metadata:**
```json
{
  "specversion": "1.0",
  "type": "com.example.v1.user.created",
  "source": "/api/users/v1",
  "id": "user-abc123-created",
  "time": "2025-12-25T12:00:00Z",
  "data": {
    "version": "1.0",
    "userId": "12345",
    "email": "user@example.com",
    "createdAt": "2025-12-25T11:59:00Z"
  }
}
```

---

## Troubleshooting Guide

### Events Not Being Consumed

**Check 1: KafkaSource status**
```bash
kubectl get kafkasource
# Should show READY = True
```

**Check 2: Kafka source dispatcher**
```bash
kubectl get pods -n knative-eventing -l app=kafka-source-dispatcher
# Should be Running
```

**Check 3: Produce test event**
```bash
make kafka-send-event
{% if env_local %}
make dev-logs  # Should see event logged
{% endif %}
```

### High Latency

**Check 1: Consumer lag**
```bash
make kafka-consumer-lag
# If LAG > 1000, investigate
```

**Check 2: Service scaling**
```bash
kubectl get pods
# Should see multiple replicas under load
```

**Check 3: Resource limits**
```bash
kubectl top pods
# Check if hitting CPU/memory limits
```

### DLQ Receiving Events

**Check 1: View DLQ logs**
```bash
make kafka-dlq-logs
```

**Check 2: Check service errors**
```bash
{% if env_local %}
make dev-logs | grep -i error
{% endif %}
```

**Check 3: Review delivery spec**
- Is retry count too low?
- Is backoff too aggressive?
- Is service timing out?

### App Returns HTTP 400 for Broker Events

**Symptom:** `kafka-broker-dispatcher` logs
`failed to send event to subscriber ... statusCode=400`, while the app logs
`missing field message`.

**Cause:** the Knative Kafka broker dispatcher posts a **structured CloudEvent
JSON body together with `ce-*` headers**. An extractor that treats any `ce-*`
header as binary mode reads the whole envelope as the payload type and fails to
deserialize it. Direct binary POSTs and structured POSTs without headers work,
which makes the failure look payload-specific.

**Check:** reproduce the dispatcher shape locally:

```bash
curl -i -X POST http://localhost:8080/ \
  -H 'content-type: application/json' \
  -H 'ce-specversion: 1.0' \
  -H 'ce-id: test-1' \
  -H 'ce-source: /apis/v1/namespaces/default/kafkasources/test' \
  -H 'ce-type: dev.knative.kafka.event' \
  -d '{"specversion":"1.0","id":"test-1","source":"/apis/v1/namespaces/default/kafkasources/test","type":"dev.knative.kafka.event","data":{"message":"hi"}}'
```

The bundled `axum-cloudevents` extractor detects the structured body and
prefers it over the headers, so the template's `CloudEvent<Ping>` handler
accepts the dispatcher shape as-is. If your handler routes several event types,
use `CloudEvent<serde_json::Value>` (as `src/handlers/events.rs` does for
scheduled work and bucket notifications) and validate `event.data` yourself.

### Kafka Connection Issues

**Check 1: Kafka broker health**
```bash
kubectl exec -n kafka kafka-0 -- kafka-broker-api-versions \
  --bootstrap-server localhost:9092
```

**Check 2: KafkaSource logs**
```bash
kubectl logs -n knative-eventing -l app=kafka-source-dispatcher
```

**Check 3: Network connectivity**
```bash
# From KafkaSource dispatcher pod
kubectl exec -n knative-eventing <dispatcher-pod> -- \
  nc -zv kafka.kafka.svc.cluster.local 9092
```

---

## Additional Resources

- **Knative Eventing**: https://knative.dev/docs/eventing/
- **Kafka Source Guide**: https://knative.dev/docs/eventing/sources/kafka-source/
- **CloudEvents Spec**: https://cloudevents.io/
- **Kafka Documentation**: https://kafka.apache.org/documentation/
- **Apache Kafka®**: https://kafka.apache.org/

---

## Next Steps

1. ✅ Review [KNATIVE_EVENTING.md](KNATIVE_EVENTING.md) for general CloudEvents usage
2. ✅ Update `src/handlers/events.rs` with your event types and business logic
3. ✅ Implement event type routing pattern for multiple event types
4. ✅ Add idempotency checks using `event.id()`
5. ✅ Configure appropriate error handling (temporary vs permanent failures)
6. ✅ Set up monitoring for consumer lag and DLQ messages
7. ✅ For multiple topics, create additional KafkaSource resources
8. ✅ In production, build custom DLQ handler service
9. ✅ Configure TLS/SASL if using secure Kafka clusters
