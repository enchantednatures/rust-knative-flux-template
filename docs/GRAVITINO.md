{%- assign project_kebab = project_name | replace: "_", "-" -%}
{%- assign gravitino_connection_name = project_kebab | truncate: 42, "" | append: "-gravitino-connection" -%}
# Apache Gravitino Lakehouse Component (Experimental)

> **Status: Experimental.** The `ksvc` chart's Gravitino component and this
> template wiring are a first cut. The chart keeps both metadata stores
> external, does not provision databases, and does not implement Iceberg REST
> client authentication.

This project was generated with `feature_gravitino=true`. The platform chart
(`ksvc` 2.4.0+) renders an [Apache Gravitino](https://gravitino.apache.org/)
2.0.0 server plus its embedded Iceberg REST catalog into the release
namespace, and the application discovers the non-secret connection metadata
from the chart-owned ConfigMap.

## Generated resources

The chart renders these resources from `lakehouse.gravitino` in
`deploy/base/helmrelease.yaml`:

| Resource | Name | Notes |
| --- | --- | --- |
| Deployment | `{{ project_name | replace: "_", "-" }}-gravitino` | Main Gravitino API on port `{{ gravitino_port }}` and Iceberg REST on port `{{ gravitino_iceberg_port }}` |
| Service | `{{ project_name | replace: "_", "-" }}-gravitino` | Exposes `http` and `iceberg` ports |
| ConfigMap | `{{ project_name | replace: "_", "-" }}-gravitino-config` | Non-secret `gravitino.conf` |
| ConfigMap | `{{ gravitino_connection_name }}` | Consumer contract: `uri`, `catalog`, `warehouse` |
| PodDisruptionBudget | `{{ project_name | replace: "_", "-" }}-gravitino` | Only when `gravitino_pdb_enabled=true` |

The Iceberg REST endpoint is served on the auxiliary service port at `/iceberg`.
The connection ConfigMap value is:

```text
uri:       http://{{ project_kebab }}-gravitino.{{ target_namespace }}.svc.cluster.local:{{ gravitino_iceberg_port }}/iceberg
catalog:   {{ gravitino_catalog_name }}
warehouse: s3://<warehouse-bucket>/{{ gravitino_warehouse_path }}
```

Knative is **not** required for Gravitino itself; it renders a standard
Deployment and Service in both `Knative` and `Deployment` workload modes.
`cert-manager` is also not required. Knative Serving (or another cluster
ingress) is only needed for the application workload when
`workload_type = "Knative"`.

## Prerequisites

1. **External relational databases (PostgreSQL or MySQL).** Gravitino does not
   provision databases. Provide two JDBC URLs:
   - `gravitino_metastore_jdbc_url` (`jdbc:postgresql://...` or
     `jdbc:mysql://...`) for Gravitino's own catalog definitions;
   - `gravitino_iceberg_jdbc_url` for the Iceberg JDBC catalog.
   The databases/schemas must already exist before the HelmRelease reconciles.
2. **JDBC credential Secrets.** Usernames and passwords are referenced with
   `secretKeyRef` only; no credentials are written to ConfigMaps or values.
   Create the Secrets referenced by the generation prompts (default names
   `gravitino-metastore` and `gravitino-iceberg`, keys `username`/`password`):

   ```bash
   kubectl create secret generic gravitino-metastore \
     --from-literal=username='gravitino' \
     --from-literal=password='<secret>' \
     -n {{ target_namespace }}

   kubectl create secret generic gravitino-iceberg \
     --from-literal=username='iceberg' \
     --from-literal=password='<secret>' \
     -n {{ target_namespace }}
   ```

   Adjust the names/keys when you change the `gravitino_*_secret_*` prompts.
3. **S3 warehouse bucket.** The warehouse reuses an existing `objectBuckets`
   entry (`gravitino_warehouse_bucket_ref`, default `app-data`). The chart
   derives the bucket name, endpoint/region, and claim-named Secret
   (`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`) from that entry, so the
   cluster needs the Rook/Ceph bucket provisioner (`ObjectBucketClaim` CRDs)
   and a bucket StorageClass with `reclaimPolicy: Retain`. Credentials stay in
   the provisioner-generated Secret; no MinIO defaults are embedded.
4. **Gravitino image.** The default `apache/gravitino:2.0.0` is pinned; the
   chart rejects the `latest` tag.

## Prompts and values

Generation prompts under `feature_gravitino=true` are recorded in
`.cargo-generate/values.toml` and mapped to chart values:

| Placeholder | Chart value | Default |
| --- | --- | --- |
| `gravitino_image_repository` | `lakehouse.gravitino.image.repository` | `apache/gravitino` |
| `gravitino_image_tag` | `lakehouse.gravitino.image.tag` | `2.0.0` |
| `gravitino_image_pull_policy` | `lakehouse.gravitino.image.pullPolicy` | `IfNotPresent` |
| `gravitino_replicas` | `lakehouse.gravitino.replicas` | `1` |
| `gravitino_port` | `lakehouse.gravitino.port` | `8090` |
| `gravitino_iceberg_port` | `lakehouse.gravitino.iceberg.port` | `9001` |
| `gravitino_service_type` / `gravitino_service_port` | `lakehouse.gravitino.service.*` | `ClusterIP` / `8090` |
| `gravitino_catalog_name` | `lakehouse.gravitino.iceberg.catalogName` | `lakehouse` |
| `gravitino_pdb_enabled` | `lakehouse.gravitino.podDisruptionBudget.enabled` | `false` |
| `gravitino_cpu_request` / `gravitino_cpu_limit` | `resources.requests/limits.cpu` | `250m` / `1` |
| `gravitino_memory_request` / `gravitino_memory_limit` | `resources.requests/limits.memory` | `512Mi` / `1Gi` |
| `gravitino_metastore_jdbc_url` | `lakehouse.gravitino.metastore.jdbcUrl` | external PostgreSQL URL |
| `gravitino_metastore_{user,password}_secret_{name,key}` | `lakehouse.gravitino.metastore.*SecretRef` | `gravitino-metastore` / `username` / `password` |
| `gravitino_iceberg_jdbc_url` | `lakehouse.gravitino.iceberg.jdbc.url` | external PostgreSQL URL |
| `gravitino_iceberg_{user,password}_secret_{name,key}` | `lakehouse.gravitino.iceberg.jdbc.*SecretRef` | `gravitino-iceberg` / `username` / `password` |
| `gravitino_warehouse_bucket_ref` | `lakehouse.gravitino.iceberg.warehouse.bucketRef` | `app-data` |
| `gravitino_warehouse_path` | `lakehouse.gravitino.iceberg.warehouse.path` | `warehouse` |
| `gravitino_warehouse_region` | `lakehouse.gravitino.iceberg.warehouse.region` (optional override) | empty (derive from bucket) |
| `gravitino_warehouse_endpoint_url` | `lakehouse.gravitino.iceberg.warehouse.endpointURL` (optional override) | empty (derive from bucket) |
| `gravitino_warehouse_path_style_access` | `lakehouse.gravitino.iceberg.warehouse.pathStyleAccess` | `true` |

The overlays declare `objectBuckets.app-data` per environment (with the
environment's Ceph RGW `endpointURL` when Gravitino is enabled), and the base
HelmRelease passes the connection ConfigMap keys to the application as:

| Environment variable | ConfigMap key |
| --- | --- |
| `APP__LAKEHOUSE__REST_URI` | `uri` |
| `APP__LAKEHOUSE__CATALOG` | `catalog` |
| `APP__LAKEHOUSE__WAREHOUSE` | `warehouse` |

The generated service exposes these as `lakehouse.rest_uri`,
`lakehouse.catalog`, and `lakehouse.warehouse` in `config/default.toml` (with
`APP__LAKEHOUSE__*` env overrides). Use them with a DataFusion/Iceberg REST
client or pass them to a `make add-dataflow-service --lakehouse` service. The
main service does not bundle a lakehouse query engine by default.

## Unsupported: Iceberg REST client authentication

`lakehouse.gravitino.iceberg.auth` is **not exposed** as a generation prompt and
is not rendered. Pinned Gravitino 2.0.0 has no Secret-backed client-auth
configuration for the Iceberg REST endpoint; the chart fails render validation
if `iceberg.auth.enabled`, `existingSecret.name`, or `existingSecret.key` is
set. Leave REST authentication off, or terminate/authenticate at your ingress
or service mesh. The values snapshot records `feature_gravitino` and its
supported prompts only.

## Local Kind

Kind has no external PostgreSQL/MySQL schemas for Gravitino's metadata stores.
`deploy/dev/app-overlay` clears `objectBuckets` and sets
`lakehouse.gravitino.enabled: false` for `make local-up`; the application's
ConfigMap references are marked `optional: true`, so the local app still starts
without the connection ConfigMap. Test Gravitino on a cluster with real external
JDBC stores and the bucket provisioner.

## Verification

```bash
# Inspect the rendered HelmRelease values
# Render the generated chart values
helm template {{ project_name | replace: "_", "-" }} deploy/chart \
  -f <(kubectl kustomize deploy/overlays/dev | yq 'select(.kind == "HelmRelease") | .spec.values') \
  -n {{ target_namespace }} >/dev/null
kubectl get configmap {{ gravitino_connection_name }} -n {{ target_namespace }} \
  -o jsonpath='{.data.uri}{"\n"}{.data.catalog}{"\n"}{.data.warehouse}{"\n"}'

# Confirm the Iceberg REST endpoint serves the catalog
kubectl port-forward svc/{{ project_name | replace: "_", "-" }}-gravitino {{ gravitino_iceberg_port }}:{{ gravitino_iceberg_port }} -n {{ target_namespace }}
curl -fsS http://localhost:{{ gravitino_iceberg_port }}/iceberg/v1/config?warehouse=s3://{{ project_name | replace: "_", "-" }}-app-data/{{ gravitino_warehouse_path }}
```

See the chart's `values.yaml` (ksvc 2.6.0, `lakehouse.gravitino`) for the full
value reference.
