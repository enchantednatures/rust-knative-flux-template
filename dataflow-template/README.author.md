# Dataflow service sub-template (author guide)

`dataflow-template/` is the companion cargo-generate sub-template to
`service-template/`. It is selected positionally by
`scripts/add-dataflow-service.sh` (which delegates to `scripts/add-service.sh
--template dataflow-template`) and is never rendered at the repository root.

Invocation:

```bash
cargo generate --git <repo> dataflow-template \
  --name <service-slug> --init \
  --template-values-file <values.toml> \
  --destination <workspace>/services/<service-slug>
```

Do not add `[template] sub_templates`: cargo-generate 0.23.x treats it as an
interactive chooser and fails non-interactive generation.

Key contracts:

- `ingestion_direct` and `kafka_source` are mutually exclusive. The wrapper
  defaults to direct `rdkafka` consumption and rejects `knative-source` for
  Deployment workloads.
- Knative workers render `minScale >= 1` and `maxScale <= partition count`
  (default 1) because Timely state is per pod.
- `lakehouse = true` renders `src/lakehouse.rs`, the runtime-gated `POST /query`
  handler, and pinned DataFusion/Iceberg/OpenDAL dependencies. The snapshot
  field exists in both phases so `make template-update` round-trips cleanly.
- The deploy unit reuses the project S3 claim, Redis secret, Kafka broker and
  image-update conventions; it never provisions a catalog, bucket, or broker.
