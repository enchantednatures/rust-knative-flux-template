# Timely Dataflow services

`make add-dataflow-service` adds a stateful stream-processing service that
combines Axum on port 8080, a Timely Dataflow worker group on dedicated OS
threads, Kafka ingestion, and an optional DataFusion/Iceberg/OpenDAL lakehouse
path. It is backed by `scripts/add-dataflow-service.sh`, which delegates to
`scripts/add-service.sh --template dataflow-template` so workspace-member
detection, manifest validation, overlay registration, image-update wiring, and
`.cargo-generate/values.toml` snapshots are shared with `make add-service`.

## Usage

```bash
make add-dataflow-service NAME=orders-stream
# or directly
scripts/add-dataflow-service.sh --name orders-stream \
  --workload knative \
  --kafka-consumer direct \
  --kafka-topic orders-events \
  --kafka-consumer-group orders-stream-consumers \
  --timely-workers 1
```

Useful options:

| Option | Default | Notes |
| --- | --- | --- |
| `--name <slug>` | required | kebab-case service slug |
| `--workload knative\|deployment` | `knative` | Deployment cannot use `knative-source` |
| `--kafka-consumer direct\|knative-source` | `direct` | Mutually exclusive ingestion paths |
| `--direct-kafka` | - | Alias for `--kafka-consumer direct` |
| `--kafka-source` / `--no-kafka-source` | off | Alias for the source-mode path |
| `--kafka-topic <name>` | `<slug>-events` | Created/wired by the user if absent |
| `--kafka-consumer-group <name>` | `<slug>-consumers` | One owner per group/topic |
| `--kafka-broker <host:port>` | detected | Overrides all environments |
| `--timely-workers <n>` | `1` | Timely worker threads per pod |
| `--knative-min-scale <n>` | `1` | Must be `>= 1` |
| `--knative-max-scale <n>` | `1` | Keep `<=` topic partition count |
| `--lakehouse` / `--no-lakehouse` | off | Enables the optional lakehouse path |
| `--gravitino-uri <url>` | `http://gravitino:9001/iceberg/` | Iceberg REST catalog |
| `--lakehouse-warehouse <uri>` | `s3://<project>-app-data/warehouse` | Warehouse on the project S3 claim |
| `--s3` / `--no-s3` | detected | Required by `--lakehouse` |
| `--probe-cluster` | off | Read-only Kubernetes probe (opt-in) |
| `--dry-run` / `--force` | off | Same semantics as `add-service.sh` |

The generator fails fast on invalid slugs, conflicting ingestion flags,
Deployment + `knative-source`, missing S3 claim for `--lakehouse`, or invalid
scale/worker values.

## Generated service

- `src/events.rs` defines one service-specific `*Event` envelope (`id`,
  `event_type`, `occurred_at`, `payload`) and a shared decoder used by both
  ingestion paths. Missing or invalid `occurred_at` falls back to the Kafka
  record timestamp.
- Direct mode (`rdkafka`) sets `enable.auto.commit=false`, uses
  `cooperative-sticky` assignment, and commits an offset only after the
  corresponding Timely micro-batch has been stepped. Decode failures increment
  `dataflow_decode_errors_total` and are skipped instead of killing the worker.
- Source mode serves `POST /` and `POST /events` with the
  `axum_cloudevents::CloudEvent<T>` extractor, normalizes `event.data`, and uses
  non-blocking enqueue: 202 when accepted, 503 with `Retry-After` when full or
  closed. The two modes are mutually exclusive at generation time.
- A bounded `crossbeam_channel` (capacity `APP__TIMELY__QUEUE_CAPACITY`, default
  1024) connects async ingress to a Timely worker group spawned with
  `timely::Config::process` (never `execute_from_args`). The worker wakes on
  `recv_timeout`, processes micro-batches, advances event-time epochs with a
  lateness clamp, and advances watermarks on idle ticks.
- Metrics include `dataflow_events_received_total`,
  `dataflow_events_processed_total`, `dataflow_ingress_rejected_total{reason}`,
  `dataflow_decode_errors_total`, `dataflow_events_late_total`,
  `dataflow_queue_depth`, `dataflow_batch_size`, and
  `dataflow_worker_step_duration_seconds`.
- SIGTERM stops HTTP/Kafka intake first, drains queued events, joins the Timely
  worker group within `shutdown_timeout_ms`, then shuts down the shared
  `service-core` runtime. `/health/ready` fails if the worker dies or Kafka
  ingestion is not ready.

## State, scaling, and delivery semantics

Timely state is in-memory and per pod. The starter topology is stateless
(map/filter/state metrics); if you add stateful operators:

- Shard state by Kafka partition and key events by the entity key.
- Run one Timely worker per pod initially and keep replicas <= the topic's
  partition count.
- Knative workers render `minScale >= 1` (default 1) and a bounded `maxScale`
  (default 1). Scale-to-zero discards in-memory state, and scaling out beyond
  one pod splits partitions across pods.
- Delivery is at-least-once. Rebuild state by replay after a crash/rebalance
  and make sinks idempotent (for example overwrite deterministic
  `(topic, partition, window)` objects). Durable checkpointing is out of scope
  for v1.

## Optional lakehouse (`--lakehouse`)

Gravitino/Iceberg and object storage are external infrastructure, not
provisioned by this generator. Enable `feature_s3` in the platform project so
the service can reuse the `<project>-app-data` Secret/ConfigMap, then configure
`APP__LAKEHOUSE__REST_URI`, `APP__LAKEHOUSE__WAREHOUSE`, and optionally
`APP__LAKEHOUSE__QUERY_TOKEN`. Platform projects can also enable
`feature_gravitino` to deploy the chart-managed Gravitino server and discover
the endpoint from the `<project>-gravitino-connection` ConfigMap (see
`docs/GRAVITINO.md`). The lakehouse dependencies are pinned only in the
generated service's `Cargo.toml` (DataFusion 54.2.0, Arrow JSON 58.3.0,
Iceberg 0.11.0 suite, OpenDAL 0.58.2) and require Rust 1.95 for that variant.

`POST /query` is never exposed by default:
`APP__LAKEHOUSE__QUERY_ENABLED=false` in every overlay. When explicitly enabled
the endpoint requires one parsed read-only `SELECT`, `EXPLAIN`, or `SHOW`
statement, rejects DDL/DML/COPY/`CREATE EXTERNAL TABLE`/multi-statement input,
is read-only via DataFusion `SQLOptions`, bounds rows, timeout, concurrency, and
memory, and supports optional bearer-token auth. Error bodies never include
paths, URLs, or credentials. Keep it behind ingress authentication and
NetworkPolicy in production.

## Updates

The service snapshot records `[template] subfolder = "dataflow-template"` and
`[template] version`, so `make template-update NAME=<slug>` re-renders with the
correct sub-template and three-way merges changes. Generation inputs are
recorded in `services/<slug>/.cargo-generate/values.toml`.
