# PostgreSQL Operations Guide

Complete guide for deploying, managing, and troubleshooting CloudNativePG PostgreSQL clusters in Kubernetes.

## Table of Contents

1. [Quick Start](#quick-start)
2. [Deployment](#deployment)
3. [Configuration](#configuration)
4. [Operations](#operations)
5. [Troubleshooting](#troubleshooting)
6. [Advanced Topics](#advanced-topics)
7. [Best Practices](#best-practices)
8. [PgBouncer Pooler](#pgbouncer-pooler)

## Quick Start

### 1. Deploy PostgreSQL Cluster

```bash
# Deploy with dev configuration (1 instance, RustFS backups)
{% if env_local %}
{% if env_local %}
make local-up
{% endif %}
{% endif %}

# Or manually
{% if env_local %}
{% if env_local %}
export KUBECONFIG=.kubeconfig-dev
{% endif %}
{% endif %}
{% if env_dev or env_local %}
{% if env_dev or env_local %}
kubectl apply -k deploy/overlays/dev/
{% endif %}
{% endif %}

# Wait for cluster to be ready (~2 minutes)
{% if env_local %}
{% if env_local %}
./scripts/dev/check-postgres-status.sh
{% endif %}
{% endif %}
```

### 2. Connect to PostgreSQL

```bash
# Get the app password from the auto-generated CNPG secret
kubectl get secret {{ project_name }}-postgres-app -o jsonpath='{.data.password}' | base64 -d

# Port-forward from local machine
{% if env_local %}
{% if env_local %}
./scripts/dev/port-forward-postgres.sh
{% endif %}
{% endif %}

# Connect with psql (user + db both come from the same secret)
psql "postgresql://app:PASSWORD@localhost:5432/app" -c '\dt'

# Or via kubectl into the primary
kubectl exec -it {{ project_name }}-postgres-1 -- psql -U app -d app
```

### 3. Create a Backup

```bash
# Trigger manual backup
{% if env_local %}
{% if env_local %}
./scripts/dev/create-backup.sh
{% endif %}
{% endif %}

# Check backup status
{% if env_local %}
{% if env_local %}
./scripts/dev/check-backup-status.sh
{% endif %}
{% endif %}
```

### 4. Restore from Backup

```bash
# Restore to specific backup
{% if env_local %}
{% if env_local %}
./scripts/dev/restore-from-backup.sh -b {{ project_name }}-postgres-backup-1704326400
{% endif %}
{% endif %}

# Point-in-time restore
{% if env_local %}
{% if env_local %}
./scripts/dev/restore-from-backup.sh -t "2024-01-03 15:30:00"
{% endif %}
{% endif %}
```

## Deployment

### Prerequisites

- Kubernetes cluster (Kind, EKS, GKE, etc.)
- kubectl configured to access cluster
- StorageClass with PVCs support
- (Optional) Prometheus Operator for monitoring

### Environment Configurations

| Environment | Cluster Size | Replication | Retention | Storage | Backups |
|------------|-------------|-------------|-----------|---------|---------|
| **dev** | 1 instance | async | 7 days | 20Gi | `<project>-postgres-backups` (Ceph RGW, RustFS on Kind) |
| **staging** | 2 instances (patched via JSON6902) | async | 14 days | 20Gi | `<project>-postgres-backups-staging` (Ceph RGW) |
| **production** | 3 instances | async | 30 days | 20Gi | `<project>-postgres-backups-prod` (Ceph RGW) |

Storage is 20Gi in the base Cluster manifest; patch `spec.storage.size` per env from the overlay if you need larger volumes.

Each environment's backup bucket is declared in the overlay (`objectBuckets`) as an `ObjectBucketClaim`. The cluster's bucket provisioner creates the bucket plus the claim-named Secret and ConfigMap; nothing is created or pasted in by hand. See [Backup & Restore Guide](POSTGRES_BACKUP_RESTORE.md) for the credential contract.

### Deployment Steps

1. **Operator install** (one-time per cluster, Flux-managed):
   ```bash
{% if env_dev or env_local %}
{% if env_dev or env_local %}
   make bootstrap dev   # applies deploy/flux/config/dev incl. cnpg-operator
{% endif %}
{% endif %}
   # Operator + Barman plugin land in the cnpg-system namespace
   # (skip the plugin with the barman_plugin_installed prompt — see below)
   ```

2. **Prepare environment overlay**:
   ```bash
   # Dev (local Kind wires ObjectStore to the bundled RustFS bucket)
{% if env_dev or env_local %}
{% if env_dev or env_local %}
   kubectl apply -k deploy/overlays/dev/
{% endif %}
{% endif %}

   # Staging / Production
   # No bucket and no credential Secret to make by hand: the overlay declares
   # the ObjectBucketClaims (postgres-backups / app-data); the cluster's bucket
   # provisioner creates each bucket plus a claim-named Secret
   # (<project>-postgres-backups[-staging|-prod]) and ConfigMap. Set the Ceph
   # RGW endpoint and a Retain StorageClass through the overlay values, then:
{% if env_staging %}
{% if env_staging %}
   kubectl apply -k deploy/overlays/staging/
{% endif %}
{% endif %}
{% if env_prod %}
{% if env_prod %}
   kubectl apply -k deploy/overlays/prod/
{% endif %}
{% endif %}
   ```

   Cluster prerequisites: the ObjectBucketClaim CRDs (shipped with Rook/Ceph)
   and an object-bucket StorageClass with `reclaimPolicy: Retain` so pruning a
   claim can't silently delete backups. Bucket names are final once a claim
   first binds, which is why each environment gets its own name.

3. **Verify deployment**:
   ```bash
   kubectl get cluster {{ project_name }}-postgres -o wide
   kubectl get pods -l postgresql={{ project_name }}-postgres -o wide
   ```

### Using a pre-installed Barman Cloud plugin

If your cluster already runs the Barman Cloud plugin, answer `yes` to the `barman_plugin_installed` prompt when generating the project. Only the plugin install is skipped; the CNPG operator itself is still installed cluster-wide by the `cnpg-operator` Flux Kustomization.

Prerequisites and caveats:

- **Existing plugin required**: the plugin must already be present in the `cnpg-system` namespace and be compatible with CNPG 1.28. Generation cannot validate the target cluster, so this is on you. The plugin name is fixed as `barman-cloud.cloudnative-pg.io`, so any recent version works with the Cluster/ScheduledBackup references.
- **Flux prune interaction**: the `cnpg-operator` Kustomization has `prune: true`. Flipping `barman_plugin_installed` from `false` to `true` after a deploy prunes the plugin resources that Kustomization created; flipping `true` back to `false` re-installs them. Either way it is a one-line change in `deploy/infrastructure/cnpg-operator/kustomization.yaml` plus a git push.
- **Version pinning**: when the template self-installs the plugin it pins v0.11.0. If you rely on a pre-installed plugin, its version is whatever your cluster runs.

## Configuration

### PostgreSQL Parameters

Core parameters are set in the base cluster manifest:

```yaml
postgresql:
  parameters:
    # Memory settings
    shared_buffers: "2Gi"        # 25% of available memory
    effective_cache_size: "6Gi"  # 75% of available memory
    
    # Connection settings
    max_connections: "300"
    
    # Replication
    synchronous_commit: "remote_apply"  # Production: zero data loss
    synchronous_standby_names: "ANY 1 (*)"
    
    # Monitoring
    log_min_duration_statement: "1000"  # Log queries > 1 second
    shared_preload_libraries: "pg_stat_statements"
```

### Environment-Specific Overrides

Patches in `deploy/overlays/*/` allow environment-specific customization:

- **Dev**: Minimal resources, async replication, single instance
- **Staging**: Moderate resources, async replication, 2 instances
- **Production**: Full resources, quorum replication, 3 instances

### Storage Configuration

By default, clusters ship 20Gi on the default StorageClass. For production, patch per env from the overlay (JSON6902 on the Cluster):

```yaml
- op: replace
  path: /spec/storage/size
  value: 200Gi
```

### Resource Limits

```yaml
resources:
  requests:
    cpu: "1"
    memory: "2Gi"
  limits:
    cpu: "2"
    memory: "4Gi"
```

## Operations

### Cluster Status

```bash
# Check cluster status
kubectl get cluster {{ project_name }}-postgres

# Detailed status
kubectl describe cluster {{ project_name }}-postgres

# Check instance status
kubectl get pods -l postgresql={{ project_name }}-postgres

# Streaming replication status
kubectl exec {{ project_name }}-postgres-1 -- psql -U postgres -c "SELECT * FROM pg_stat_replication;"
```

### Scaling

```bash
# Scale to 2 instances
kubectl patch cluster {{ project_name }}-postgres --type='json' -p='[{"op": "replace", "path": "/spec/instances", "value":2}]'

# Verify scaling
kubectl get pods -l postgresql={{ project_name }}-postgres --watch
```

### Backup Operations

#### Manual Backup

```bash
# Create on-demand backup
{% if env_local %}
{% if env_local %}
./scripts/dev/create-backup.sh
{% endif %}
{% endif %}

# Monitor backup progress
{% if env_local %}
{% if env_local %}
./scripts/dev/check-backup-status.sh
{% endif %}
{% endif %}

# List all backups in object storage
{% if env_local %}
{% if env_local %}
./scripts/dev/list-backups.sh
{% endif %}
{% endif %}
```

#### Scheduled Backups

Defined in `postgres-backup.yaml`:

```yaml
schedule: "0 2 * * *"  # Daily at 2 AM UTC
target: prefer-standby  # Use standby to reduce primary load
```

Retention policies are defined in ObjectStore CRD:

```yaml
retentionPolicy:
  base: 30     # Keep base backups for 30 days
  wal: 15      # Keep WAL files for 15 days
```

### Restore Operations

#### From Specific Backup

```bash
# Find backup name
{% if env_local %}
{% if env_local %}
./scripts/dev/check-backup-status.sh
{% endif %}
{% endif %}

# Restore to new cluster
{% if env_local %}
{% if env_local %}
./scripts/dev/restore-from-backup.sh -b <BACKUP_NAME> -n restored-cluster
{% endif %}
{% endif %}

# Verify restore
kubectl exec restored-cluster-1 -- psql -U postgres -d app -c "SELECT COUNT(*) FROM my_table;"
```

#### Point-in-Time Recovery

```bash
# Restore to specific timestamp
{% if env_local %}
{% if env_local %}
./scripts/dev/restore-from-backup.sh -t "2024-01-03 15:30:00" -n pitr-cluster
{% endif %}
{% endif %}

# Verification after PITR
kubectl exec pitr-cluster-1 -- psql -U postgres -d app -c "SELECT NOW();"
```

### High Availability

#### Automatic Failover

CloudNativePG automatically promotes standby if primary fails:

1. Primary pod becomes unavailable
2. Operator detects failure (typically < 30 seconds)
3. Standby automatically promoted to primary
4. Applications automatically fail over (within connection timeout)

Monitor failovers:

```bash
# Watch cluster events
kubectl get events -n default --sort-by='.lastTimestamp' | tail -20

# Check cluster logs for failover
kubectl logs {{ project_name }}-postgres-1 | grep -i "failover\|promote"
```

#### Manual Failover

```bash
# Delete primary pod (forces failover)
kubectl delete pod {{ project_name }}-postgres-1

# Verify new primary elected
{% if env_local %}
{% if env_local %}
./scripts/dev/check-postgres-status.sh
{% endif %}
{% endif %}
```

### Monitoring

See [POSTGRES_MONITORING.md](POSTGRES_MONITORING.md) for:

- Metrics collection and PodMonitor configuration
- Alert rules and firing conditions
- Grafana dashboard setup
- Troubleshooting and performance tuning

### Upgrades

#### Minor Version Upgrade (e.g., 16.0 → 16.1)

```bash
# CloudNativePG automatically handles minor version upgrades
# Rolling restarts with no downtime

# Trigger upgrade (optional, automatic on pod restart)
kubectl rollout restart statefulset {{ project_name }}-postgres
```

#### Major Version Upgrade (e.g., 15 → 16)

```bash
# Requires pg_upgrade or dump/restore
# More complex - beyond scope of this guide

# See CloudNativePG documentation for pg_upgrade approach
```

## Troubleshooting

### Cluster Not Starting

```bash
# Check cluster status
kubectl get cluster {{ project_name }}-postgres
kubectl describe cluster {{ project_name }}-postgres

# Check operator logs
kubectl logs -l app.kubernetes.io/name=cloudnative-pg -n cnpg-system -f

# Check pod events
kubectl describe pod {{ project_name }}-postgres-1

# Check pod logs
kubectl logs {{ project_name }}-postgres-1
```

### Pod Stuck in Pending

```bash
# Check storage availability
kubectl get pvc

# Check node resources
kubectl top nodes

# Check node availability
kubectl get nodes

# Increase PVC size if needed
kubectl patch pvc {{ project_name }}-postgres-1 -p '{"spec":{"resources":{"requests":{"storage":"50Gi"}}}}'
```

### High Replication Lag

```bash
# Check replication status
kubectl exec {{ project_name }}-postgres-1 -- psql -U postgres -c "SELECT * FROM pg_stat_replication;"

# Monitor lag in real-time
watch -n 5 'kubectl exec {{ project_name }}-postgres-1 -- psql -U postgres -c "SELECT client_addr, write_lag, flush_lag, replay_lag FROM pg_stat_replication;"'

# Causes and solutions:
# - Primary load: Increase primary resources or connection pool
# - Network latency: Check network connectivity between nodes
# - Standby overloaded: Increase standby resources or reduce client connections
# - Large transactions: Monitor with log_min_duration_statement
```

### Backup Failures

```bash
# Check backup status
{% if env_local %}
{% if env_local %}
./scripts/dev/check-backup-status.sh
{% endif %}
{% endif %}

# Check operator logs for backup errors
kubectl logs -l app.kubernetes.io/name=cloudnative-pg -n cnpg-system | grep -i "backup\|error"

# Check object storage connectivity
# For RustFS (local Kind) and Ceph RGW alike:
kubectl exec {{ project_name }}-postgres-1 -- s3cmd ls s3://{{ project_name }}-postgres-backups/

# Check the claim-named credentials secret the provisioner delivered
kubectl get secret {{ project_name }}-postgres-backups -o jsonpath='{.data}' | base64 -d
```

### Connection Issues

```bash
# Test connectivity from pod
kubectl exec -it {{ project_name }}-postgres-1 -- psql -U postgres -d postgres -c "SELECT 1;"

# Check service endpoints
kubectl get endpoints {{ project_name }}-postgres-rw
kubectl get endpoints {{ project_name }}-postgres-ro

# Port-forward for local testing
{% if env_local %}
{% if env_local %}
./scripts/dev/port-forward-postgres.sh
{% endif %}
{% endif %}

# Test local connection
psql postgresql://app:PASSWORD@localhost:5432/app
```

### Query Performance

```bash
# Check slow queries (requires log_min_duration_statement < query_time)
kubectl exec {{ project_name }}-postgres-1 -- psql -U postgres -d app -c "SELECT * FROM pg_stat_statements ORDER BY mean_exec_time DESC LIMIT 10;"

# Check table sizes
kubectl exec {{ project_name }}-postgres-1 -- psql -U postgres -d app -c "SELECT tablename, pg_size_pretty(pg_total_relation_size(schemaname||'.'||tablename)) FROM pg_tables WHERE schemaname='public' ORDER BY pg_total_relation_size(schemaname||'.'||tablename) DESC;"

# Check index usage
kubectl exec {{ project_name }}-postgres-1 -- psql -U postgres -d app -c "SELECT * FROM pg_stat_user_indexes WHERE idx_scan = 0;"
```

## Advanced Topics

### Connection Pooling with PgBouncer

PgBouncer is optional in the deployment (currently disabled due to CRD size limits). To enable:

```yaml
# In postgres-cluster.yaml
pooler:
  name: pgbouncer
  parameters:
    max_client_conn: "1000"
    default_pool_size: "25"
    min_pool_size: "5"
    pool_mode: "transaction"  # Connection pooling mode
```

### WAL Archiving and Streaming

WAL archiving to S3/RustFS is configured via:

```yaml
plugins:
  - name: barman-cloud.cloudnative-pg.io
    isWALArchiver: true
    parameters:
      barmanObjectName: postgres-backup-store
```

Monitor WAL archiving:

```bash
# Check WAL archiving status
kubectl exec {{ project_name }}-postgres-1 -- psql -U postgres -c "SELECT * FROM pg_stat_archiver;"

# List archived WAL files
aws s3 ls s3://{{ project_name }}-postgres-backups/wal/ --recursive
```

### Binary Replication Slots

For applications needing logical replication:

```bash
# Create replication slot
kubectl exec {{ project_name }}-postgres-1 -- psql -U postgres -c "SELECT * FROM pg_create_physical_replication_slot('slot_name');"

# Monitor replication slot
kubectl exec {{ project_name }}-postgres-1 -- psql -U postgres -c "SELECT * FROM pg_stat_replication_slots;"
```

### PITR Window

WAL archiving enables point-in-time recovery to any timestamp within the WAL retention period:

```bash
# Restore to specific timestamp
{% if env_local %}
{% if env_local %}
./scripts/dev/restore-from-backup.sh -t "2024-01-03 15:30:00"
{% endif %}
{% endif %}

# PITR window = Latest backup time + WAL retention days
```

## Best Practices

### Security

1. **Credentials**: Store passwords in Kubernetes Secrets
   ```bash
   kubectl create secret generic postgres-password --from-literal=password=$RANDOM_PASSWORD
   ```

2. **Network Access**: Use NetworkPolicies to restrict traffic
   ```yaml
   apiVersion: networking.k8s.io/v1
   kind: NetworkPolicy
   metadata:
     name: postgres-network-policy
   spec:
     podSelector:
       matchLabels:
         postgresql: {{ project_name }}-postgres
     policyTypes:
       - Ingress
     ingress:
       - from:
           - podSelector:
               matchLabels:
                 app: my-app
   ```

3. **Encryption**: Enable SSL/TLS for connections
   - Certificates auto-managed by CloudNativePG

4. **Backup Encryption**: Use S3 server-side encryption in production
   ```yaml
   encryptionType: sse-s3
   ```

### Performance

1. **Shared Buffers**: Set to 25% of available memory
2. **Effective Cache Size**: Set to 75% of available memory
3. **Connection Pooling**: Use PgBouncer for high connection counts
4. **Asynchronous Commits**: Safe for most workloads, improves throughput
5. **Monitoring**: Enable `shared_preload_libraries: "pg_stat_statements"`

### Reliability

1. **Backup Retention**: Keep at least 7 days of backups
2. **Test Restores**: Regularly test restore procedures
3. **Monitor Replication**: Alert on > 10 second replication lag
4. **Capacity Planning**: Monitor storage growth and plan accordingly
5. **Documentation**: Document custom configuration and procedures

### Cost Optimization

1. **Asynchronous Replication**: Use in non-critical environments
2. **Smaller Instances**: Use dev/staging overlays for non-production
3. **Compression**: backups use gzip in the shipped manifests
4. **Tiered Storage**: Archive old backups to cheaper storage
5. **Right-sizing**: Monitor resource usage and adjust requests/limits

## Additional Resources

- [CloudNativePG Documentation](https://cloudnative-pg.io/)
- [PostgreSQL Documentation](https://www.postgresql.org/docs/)
- [Kubernetes Documentation](https://kubernetes.io/docs/)
- [Monitoring Guide](POSTGRES_MONITORING.md)
- [Backup & Restore Guide](POSTGRES_BACKUP_RESTORE.md)

## Application Runtime Integration

The demo endpoints written by this template exercise the full stack: Postgres upsert (`INSERT ... ON CONFLICT (key) DO UPDATE ... RETURNING`) plus get-by-key.

```bash
# Demo endpoints (upsert + query) against the port-forwarded app
curl -X POST localhost:8080/api/v1/items -d '{"key":"alpha","value":"beta"}'
curl localhost:8080/api/v1/items/alpha
# {"id":1,"key":"alpha","value":"beta","updated_at":"..."}
```

Readiness probes the DB: `/health/ready` runs `SELECT 1` (2s timeout), returning 503 when the database is unreachable — and `/health/live` never touches the database (Knative restarts healthy pods on a DB blip otherwise).

**Configuration the app receives** (all via figment `APP__` env, matching `config/*.toml`):

| Key | Source | Default |
|-----|--------|---------|
| `APP__POSTGRES__URL` | HelmRelease env: secretKeyRef `<cluster>-app` key `uri` | empty locally |
| `postgres.ssl_mode` | TOML | `verify-full` |
| `postgres.ssl_root_cert_path` | TOML, CA secret mounted at `/etc/secrets/pg-ca/ca.crt` | `/etc/secrets/pg-ca/ca.crt` |
| `postgres.run_migrations` | TOML | `true` (advisory-locked, safe for concurrent replicas) |
| `postgres.max_connections` | TOML | 5 |

**TLS/cert story**: the operator generates a self-signed CA (secret `<cluster>-ca`, key `ca.crt`), signs server certs per node and mounts them server-side. TLS is *enforced* by the shipped pg_hba rule (`hostssl all all all scram-sha-256`). The CA cert is mounted into the Knative pod via the ksvc chart `volumes`/`volumeMounts` wiring, so sqlx connects with `sslmode=verify-full`; the operator rotates certs automatically (7d before expiry).

**Known limitations**:
- Repository issue #136 (resolved): the HelmRelease now uses a named services.app key instead of the empty-string services."" patch.
{% if env_local %}
{% if env_local %}
- Backup destinations are chart-provisioned buckets: dev/staging/prod each declare an `ObjectBucketClaim` (`<project>-postgres-backups`, `-staging`, `-prod`), and the cluster's bucket provisioner creates the bucket and delivers a claim-named Secret (keys `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`). The bucket StorageClass must set `reclaimPolicy: Retain`. On the local Kind cluster (no bucket provisioner) the dev RustFS init job creates a matching bucket, Secret and ConfigMap so `make local-up` works unchanged.
{% endif %}
{% endif %}
- PgBouncer pooling is not part of the shipped Component (the deprecated Helm values-pooler design was removed with the dead chart values block).

## PgBouncer Pooler

The optional connection pooler is a separate Kustomize Component at
`deploy/components/postgres-pooler/`, gated by the `postgres_pooler`
generate-time prompt (default: enabled) and with per-env instance counts
(`postgres_pooler_instances_{dev,staging,prod}` = 1/2/4). Enabled projects
route the sqlx pool through PgBouncer via `APP__POSTGRES__HOST`.

```bash
kubectl get pooler {{ project_name }}-postgres-rw-pooler
kubectl logs deployment/{{ project_name }}-postgres-rw-pooler --tail=100
```

How it fits (CNPG 1.28 automated integration):

- **Auth**: the operator creates the `cnpg_pooler_pgbouncer` role with a
  SECURITY DEFINER auth query (`public.user_search`) and its client TLS cert
  in the `<cluster>-pooler` secret; pgbouncer fronting postgres authenticates
  via client certs over TLS, which satisfies the Cluster's `hostssl` pg_hba.
  Your `app` password (from `<cluster>-app`) is verified against its SCRAM
  verifier through the same auth query, so no extra secret is needed.
- **TLS**: `client_tls_sslmode: require` in the shipped Pooler forces client
  TLS; the pooler PRESENTS the Cluster's server certificate (`<cluster>-server`).
  Because that cert's SANs cover only the `-rw/-ro/-r` service names, the
  shipped Cluster registers the pooler's service name in
  `spec.certificates.serverAltDNSNames`, and the app passes `verify-full`
  against the same CNPG CA as before.
- **App wiring**: `APP__POSTGRES__HOST` (in k8s) rewrites the `uri` from the
  operator secret to point at `<project>-postgres-rw-pooler`; the pool
  config (`max_connections`, timeouts) is unchanged. `pool_mode: transaction`
  and `max_prepared_statements: 200` keep sqlx's prepared statements sane in
  transaction pooling.
- **Storage class**: `postgres_storage_class` (default `standard`) is rendered
  into the Cluster's `spec.storage.storageClass`; per-env overlays may still
  patch it.
- **Pooling off**: set `postgres_pooler=false` at generate time and the CR
  (and the app env) is simply absent; the sqlx pool talks to `<cluster>-rw`
  directly.

## Support

For issues or questions:

1. Check the [Troubleshooting](#troubleshooting) section
2. Review CloudNativePG operator logs
3. Check PostgreSQL cluster events: `kubectl get events`
4. Consult official documentation
5. Open an issue in the repository
