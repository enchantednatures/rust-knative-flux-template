# Frequently Asked Questions

Common questions about {{ project_name }}.

## Table of Contents

- [General](#general)
- [Development](#development)
- [Deployment](#deployment)
- [Configuration](#configuration)
- [Troubleshooting](#troubleshooting)
- [Performance](#performance)

---

## General

### What is {{ project_name }}?

{{ project_name }} is a production-ready Rust microservice template built for:
{% if workload_type == "Deployment" %}
- **Deployment**: Long-running workload with fixed replicas
{% else %}
- **Knative Serving**: Serverless auto-scaling
{% endif %}
- **FluxCD**: GitOps deployment
- **OpenTelemetry**: Observability stack
{% if feature_s3 %}
- **S3/RustFS**: Optional object storage
{% endif %}

It provides a complete starting point for building cloud-native services.

### Why Rust?

- **Performance**: Compiled to native code, fast execution
- **Safety**: Memory safety without garbage collection
- **Concurrency**: Async/await with Tokio
- **Type-Safe**: Compiler catches many errors at compile time

{% if workload_type == "Deployment" %}
### Why a Deployment instead of Knative?

- **Long-lived connections**: No 300s Knative request timeout
- **No cold starts**: Replicas stay running
- **Rolling updates**: Direct control over replicas and draining
- **Ingress-friendly**: Standard `networking.k8s.io/v1` Ingress

Knative-only features (Flagger, KafkaSource/Trigger, PingSource,
DomainMapping) are not generated for this workload.
{% else %}
### Why Knative Serving?

- **Serverless**: Automatic scale-to-zero
- **Auto-scaling**: Handles traffic spikes automatically
- **Simple**: Deploy as a service, Knative handles pods
- **Industry Standard**: Used by major cloud providers
{% endif %}

### Why FluxCD?

- **GitOps**: Infrastructure state in Git
- **Automated**: Syncs changes automatically
- **Auditable**: Full Git history of deployments
- **Reproducible**: Same environment from Git

### How do I pull template updates into this project?

The answers used to generate the project are recorded in
`.cargo-generate/values.toml` (and per service in
`services/<slug>/.cargo-generate/values.toml`). Use the helper:

```bash
git switch -c template-update
make template-update                 # preview; writes nothing
make template-update APPLY=1         # three-way merge into the working tree
```

It re-renders the template at the recorded release (base) and the target ref
(theirs) and merges, so local edits survive. A dry run is the default; conflicts
are left in the files with `<<<<<<<` markers. See `docs/UPGRADING.md`.

---

## Development

{% if env_local %}
### How do I start local development?

```bash
# Start development environment
{% if env_local %}
{% if env_local %}
make local-up
{% endif %}
{% endif %}

# Run application (in another terminal)
cargo run

# Or with auto-reload
cargo watch -q -c -w src -x run

# Set up port forwarding (in another terminal)
{% if env_local %}
{% if env_local %}
make dev-forward
{% endif %}
{% endif %}
```

{% if env_local %}
{% if env_local %}
### What services are started with make local-up?
{% endif %}
{% endif %}

- **Kind Kubernetes Cluster** - Local Kubernetes environment
{% if workload_type == "Deployment" %}- **Deployment** - Long-running workload{% else %}- **Knative Serving** - Serverless framework{% endif %}
{% if feature_redis %}- **Redis** (port 6379) - Caching/sessions
{% endif %}{% if feature_s3 %}
- **RustFS** (port 9000) - S3-compatible storage
- **RustFS Console** (port 9001) - Web UI
{% endif %}
- **OpenTelemetry Collector** (port 4317) - Telemetry collection
- **Jaeger** (port 16686) - Distributed tracing UI
- **Prometheus** (port 9090) - Metrics UI
{% else %}
### How do I run locally?

This project was generated without the local Kind environment (`env_local = false`).
Run the application with `cargo run` (or `cargo watch` if installed) and point
`APP__*` environment variables at reachable dependencies.
{% endif %}

### How do I add a new API endpoint?

1. Create handler in `src/handlers/`:

```rust
use axum::{Json, response::IntoResponse};

pub async fn my_handler() -> impl IntoResponse {
    Json(json!({"message": "Hello!"}))
}
```

2. Export in `src/handlers/mod.rs`:

```rust
mod my_handler;
pub use my_handler::my_handler;
```

3. Add route in `src/routes.rs`:

```rust
.route("/api/my-endpoint", get(handlers::my_handler))
```

### How do I run tests?

```bash
# Unit tests
cargo test

# Integration tests require enabled dependencies such as Redis/RustFS/PostgreSQL
{% if env_local %}make local-up
{% endif %}cargo test --all-features -- --ignored --test-threads=1

# End-to-end tests run in CI (see docs/TESTING.md){% if env_local %}; reproduce locally with
{% if env_local %}
{% if env_local %}
# make local-up && make dev-test{% endif %}
{% endif %}
{% endif %}
```

### What IDE do you recommend?

- **VS Code**: With `rust-analyzer` extension
- **CLion**: With Rust plugin
- **IntelliJ IDEA**: With Rust plugin

Recommended VS Code extensions:
- `rust-lang.rust-analyzer`
- `vadimcn.vscode-lldb`
- `tamasfe.even-better-toml`

---

## Deployment

### How do I deploy to Kubernetes?

{% if env_dev or env_local or env_staging or env_prod %}
{% if env_prod %}{% assign faq_env = "prod" %}{% elsif env_staging %}{% assign faq_env = "staging" %}{% else %}{% assign faq_env = "dev" %}{% endif %}
**Manual**:
```bash
kubectl apply -k deploy/overlays/{{ faq_env }}
```

**Via FluxCD (GitOps)**:
```bash
# Bootstrap FluxCD
flux bootstrap github --owner=your-org --repo=your-repo

# Create Kustomization
flux create kustomization {{ project_name }} \
  --source=GitRepository/{{ project_name }} \
  --path=deploy/overlays/{{ faq_env }}
```
{% else %}
This is a base-only project with no environment overlays; see
`docs/ENVIRONMENTS.md`.
{% endif %}

### What's the difference between the overlays?

{% if env_dev or env_local %}- **dev**: Development environment (min resources, debug logging)
{% endif %}{% if env_staging %}- **staging**: Pre-production environment (moderate resources)
{% endif %}{% if env_prod %}- **prod**: Production (maximum resources, warn logging)
{% endif %}

### How do I rollback a deployment?

{% if workload_type == "Deployment" %}
```bash
# Temporary rollback to the previous ReplicaSet; Flux will reconcile Git again.
kubectl rollout undo deployment/{{ project_name }} -n {{ project_name }}
```

For a permanent rollback, revert the Git commit and let Flux reconcile.
{% else %}
```bash
# Rollback to previous revision
kubectl rollout undo deployment/{{ project_name }} -n {{ project_name }}

# Rollback to specific revision
kubectl set traffic {{ project_name }} \
  --revision={{ project_name }}-00001 \
  --percent=100 \
  -n {{ project_name }}
```
{% endif %}

{% if workload_type == "Knative" %}
### How does Knative auto-scaling work?

Knative measures:
- **Concurrent requests** per pod
- **Request latency**

Based on these metrics, it:
- Scales up when traffic increases
- Scales down when traffic decreases
- Scales to zero after 5 minutes of no traffic

**Configuration**:
```yaml
autoscaling.knative.dev/minScale: "5"
autoscaling.knative.dev/maxScale: "100"
autoscaling.knative.dev/target: "100"  # Target concurrency
```
{% endif %}

---

## Configuration

### How do I configure the application?

Three methods (priority order):

1. **Environment Variables** (highest priority):
```bash
export APP__SERVER__PORT=9000
```

2. **Environment Config File**:
```toml
# config/development.toml
[server]
port = 9000
```

3. **Default Config File**:
```toml
# config/default.toml
[server]
port = 8080
```

### How do I manage secrets?

**Never commit secrets to Git!** Use one of these:

{% if feature_redis %}
**Kubernetes Secrets**:
```bash
kubectl create secret generic {{ project_name }}-secrets \
  --from-literal=redis-url='redis://redis:6379' \
  {% if feature_s3 %}--from-literal=aws-access-key-id='...' \
  --from-literal=aws-secret-access-key='...' \
  {% endif %}
```

**External Secrets Operator**:
```yaml
apiVersion: external-secrets.io/v1beta1
kind: ExternalSecret
metadata:
  name: {{ project_name }}-secrets
spec:
  secretStoreRef:
    name: aws-secrets-manager
  data:
  - secretKey: redis-url
    remoteRef:
      key: /{{ project_name }}/production/redis-url
```
{% else %}
No runtime secret is required for Redis when `feature_redis=false`. Add
project-specific keys to a `<project>-secrets` Secret only when your handlers
need them.
{% endif %}

### How do I configure {% if feature_s3 %}S3{% elsif feature_redis %}Redis{% else %}external dependencies{% endif %}?

{% if feature_s3 %}
**Environment Variables**:
```bash
export APP__S3__ENDPOINT=https://s3.amazonaws.com
export APP__S3__BUCKET=my-bucket
export APP__S3__REGION=us-east-1
export AWS_ACCESS_KEY_ID=your-key
export AWS_SECRET_ACCESS_KEY=your-secret
```

**Config File**:
```toml
[s3]
endpoint = "https://s3.amazonaws.com"
bucket = "my-bucket"
region = "us-east-1"
```

{% elsif feature_redis %}
**Environment Variables**:
```bash
export APP__REDIS__URL=redis://redis-cluster:6379
```

**Config File**:
```toml
[redis]
url = "redis://redis-cluster:6379"
```
{% else %}
This project is stateless: Redis and S3 are disabled (`feature_redis=false`,
`feature_s3=false`), so there are no template-provided dependency settings to
configure. Regenerate with `feature_redis=true` or `feature_s3=true` to add
them.
{% endif %}

---

## Troubleshooting

### Why is my service not ready?

Check:
```bash
# Pod status
kubectl get pods -n {{ project_name }}

# Workload status
{% if workload_type == "Deployment" %}
kubectl get deployment,service,pdb {{ project_name }} -n {{ project_name }}
{% else %}
kubectl get ksvc {{ project_name }} -n {{ project_name }}
{% endif %}

# Pod logs
kubectl logs deployment/{{ project_name }} -n {{ project_name }}

# Workload details
{% if workload_type == "Deployment" %}
kubectl describe deployment {{ project_name }} -n {{ project_name }}
{% else %}
kubectl describe ksvc {{ project_name }} -n {{ project_name }}
{% endif %}
```

Common causes:
- **ImagePullBackOff**: Registry credentials incorrect
- **CrashLoopBackOff**: Application error, check logs
- **ConfigMissing**: ConfigMap or Secret not found

See `docs/TROUBLESHOOTING.md` for detailed solutions.

### Why are tests failing?

```bash
{% if env_local %}# Start development environment
{% if env_local %}
{% if env_local %}
make local-up
{% endif %}
{% endif %}

{% endif %}# Run tests with output
cargo test -- --nocapture

# Run integration tests
cargo test -- --ignored --nocapture
```

Common causes:
{% if env_local %}- **Services not running**: Check `make dev-status`
{% endif %}- **Port conflicts**: Check `lsof -i :8080`
{% if env_local %}- **Kubernetes issues**: Check `export KUBECONFIG=.kubeconfig-dev && kubectl get pods`
{% endif %}

### Why is {% if feature_s3 %}S3{% elsif feature_redis %}Redis{% else %}a dependency{% endif %} connection failing?

{% if feature_s3 %}
**Check RustFS**:
```bash
# Is RustFS running?
docker ps | grep rustfs

# Test connectivity
curl http://localhost:9000/health/live

# Check credentials
echo $AWS_ACCESS_KEY_ID
echo $AWS_SECRET_ACCESS_KEY
```

**Check bucket exists**:
```bash
docker exec -it rustfs rc ls local/
```

{% elsif feature_redis %}
**Check Redis**:
```bash
# Is Redis running?
docker ps | grep redis

# Test connectivity
redis-cli -h localhost -p 6379 ping

# Check URL format
echo $APP__REDIS__URL
# Should be: redis://localhost:6379
```

{% else %}
This stateless project has no Redis/S3 dependency to check. Verify the pod is
ready with `/health/ready` and review the application logs instead.
{% endif %}

### Why is FluxCD not syncing?

```bash
# Check GitRepository status
kubectl get gitrepository -n {{ project_name }}

# Check Kustomization status
kubectl get kustomization -n {{ project_name }}

# Sync manually
flux reconcile kustomization {{ project_name }} -n {{ project_name }}

# Check logs
kubectl logs -n flux-system deployment/source-controller
kubectl logs -n flux-system deployment/kustomize-controller
```

---

## Performance

### How do I improve response times?

1. **Check traces** in Jaeger: Identify slow operations
2. **Check metrics** in Prometheus: High latency endpoints
3. **Optimize code**: Review slow spans
4. **Scale up**: Increase resources or replicas
5. **Cache**: Add caching for frequent operations
6. **{% if feature_s3 %}Buffer S3: Stream uploads instead of loading into memory{% elsif feature_redis %}Use connection pooling: Reuse the Redis connection{% else %}Reduce allocations in hot paths{% endif %}

### How do I handle high traffic?

{% if workload_type == "Deployment" %}
Deployment replicas stay running; set `workload.replicas` in the overlay or
base HelmRelease and let Flux reconcile. There is no scale-to-zero.
{% else %}
**Knative auto-scales automatically**, but you can tune:

```yaml
annotations:
  autoscaling.knative.dev/minScale: "10"   # Pre-warm 10 pods
  autoscaling.knative.dev/maxScale: "200"  # Scale up to 200
  autoscaling.knative.dev/target: "50"   # Target 50 concurrent req/pod
```

**Prepare for events**:
```bash
# Increase min-scale before traffic spike
kubectl patch ksvc {{ project_name }} -n {{ project_name }} \
  -p '{"spec":{"template":{"metadata":{"annotations":{"autoscaling.knative.dev/minScale":"50"}}}}}'
```
{% endif %}

### How do I reduce cold start latency?

{% if workload_type == "Deployment" %}
Deployment replicas stay running, so there is no cold start. Set the desired
replica count in `workload.replicas` and let Flux reconcile.
{% else %}
1. **Increase min-scale**: Keep warm pods
2. **Optimize startup**: Remove unnecessary initialization
3. **Preload data**: Load frequently used data at startup
4. **Use base image**: Optimize Dockerfile layers

```yaml
annotations:
  autoscaling.knative.dev/minScale: "1"  # Don't scale to zero
```
{% endif %}

---

## Support

### Where can I get help?

1. **Documentation**: Read all `docs/` directory
2. **GitHub Issues**: Search or create new issue
3. **Community**: Join Slack/Discord (link in README)
4. **Email**: Contact team (link in README)

### How do I report a bug?

1. Check existing issues
2. Create new issue with:
   - Description
   - Steps to reproduce
   - Expected behavior
   - Actual behavior
   - Environment details
   - Logs/error messages

### How do I request a feature?

1. Check existing feature requests
2. Create issue with:
   - Use case
   - Proposed solution
   - Alternatives considered

---

## Additional Resources

- **Getting Started**: `README.md` and `docs/DEVELOPMENT.md`
- **Development**: `docs/DEVELOPMENT.md`
- **Deployment**: `docs/DEPLOYMENT.md`
- **API**: `docs/API.md`
- **Configuration**: `docs/CONFIGURATION.md`
- **Troubleshooting**: `docs/TROUBLESHOOTING.md`
