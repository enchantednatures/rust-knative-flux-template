# Troubleshooting Guide

Common issues, error messages, and solutions for {{ project_name }}.

## Table of Contents

- [Local Development Issues](#local-development-issues)
- [Kubernetes Issues](#kubernetes-issues)
- [Runtime Errors](#runtime-errors)
- [FluxCD Issues](#fluxcd-issues)
- [Performance Issues](#performance-issues)
- [Debugging Techniques](#debugging-techniques)
- [Cluster Policy Conformance](#cluster-policy-conformance)
- [Getting Help](#getting-help)

---

## Local Development Issues

{% if feature_redis %}
### Redis Connection Refused

**Symptoms**:
```
Error: Connection refused (os error 61)
Error: Redis connection failed
```

**Solutions**:

1. Check if Redis is running:
```bash
{% if env_local %}
{% if env_local %}
make dev-status
{% endif %}
{% endif %}
# Should show redis pod in the redis namespace
```

{% if env_local %}
{% if env_local %}
2. Restart Redis (part of make local-up):
{% endif %}
{% endif %}
```bash
{% if env_local %}
{% if env_local %}
make local-down
{% endif %}
{% endif %}
{% if env_local %}
{% if env_local %}
make local-up
{% endif %}
{% endif %}
```

3. Check Redis logs:
```bash
{% if env_local %}
{% if env_local %}
export KUBECONFIG=.kubeconfig-dev
{% endif %}
{% endif %}
kubectl logs -n redis -l app=redis
```

4. Test Redis connection via port-forward (from another terminal):
```bash
{% if env_local %}
{% if env_local %}
make dev-forward
{% endif %}
{% endif %}
redis-cli -h localhost -p 6379 ping
# Expected output: PONG
```

5. Verify Redis URL in config:
```bash
grep -r "redis://" config/
# Should show: redis://redis.redis.svc.cluster.local:6379 (in-cluster)
```
{% else %}
### Stateless Service Startup

Redis is disabled (`feature_redis=false`), so there is no Redis connection to
troubleshoot. If `/health/ready` fails, check the enabled dependencies
(PostgreSQL/Kafka/S3) or the pod logs.
{% endif %}

{% if feature_s3 %}

### RustFS Connection Failed

**Symptoms**:
```
Error: Connection refused (os error 61)
Error: S3 operation failed: Connection refused
```

**Solutions**:

1. Check if RustFS is running:
```bash
{% if env_local %}
{% if env_local %}
make dev-status
{% endif %}
{% endif %}
# Should show rustfs pod in the rustfs namespace
```

{% if env_local %}
{% if env_local %}
2. Restart RustFS (part of make local-up):
{% endif %}
{% endif %}
```bash
{% if env_local %}
{% if env_local %}
make local-down
{% endif %}
{% endif %}
{% if env_local %}
{% if env_local %}
make local-up
{% endif %}
{% endif %}
```

3. Check RustFS logs:
```bash
{% if env_local %}
{% if env_local %}
export KUBECONFIG=.kubeconfig-dev
{% endif %}
{% endif %}
kubectl logs -n rustfs -l app=rustfs
```

4. Test RustFS health via port-forward (from another terminal):
```bash
{% if env_local %}
{% if env_local %}
make dev-forward
{% endif %}
{% endif %}
curl http://localhost:9000/health/live
# Expected output: OK
```

5. Verify RustFS credentials:
```bash
echo $AWS_ACCESS_KEY_ID
echo $AWS_SECRET_ACCESS_KEY
# Expected: rustfsadmin / rustfsadmin (default)
```

6. Check RustFS console:
{% if env_local %}
{% if env_local %}
- Start port forwarding: `make dev-forward`
{% endif %}
{% endif %}
- Navigate to: http://localhost:9001
- Login with: rustfsadmin / rustfsadmin
- Verify bucket exists

### S3 Bucket Not Found

**Symptoms**:
```
Error: NoSuchBucket
Error: S3 operation failed: Bucket not found
```

**Solutions**:

1. Create bucket in RustFS:
```bash
docker exec -it rustfs bash
rc alias set local http://localhost:9000 rustfsadmin rustfsadmin
rc bucket create -p local/data
exit
```

2. Verify bucket exists:
```bash
docker exec -it rustfs rc ls local/
```

3. Check bucket name in config:
```bash
cat config/development.toml | grep bucket
# Should show: bucket = "data"
```

4. Use Terraform to create bucket:
```bash
cd terraform
terraform apply
```

{% endif %}

### Port Already in Use

**Symptoms**:
```
Error: Os { code: 48, kind: AddrInUse, message: "Address already in use" }
Error: Failed to bind to address 0.0.0.0:8080
```

**Solutions**:

1. Find process using port:
```bash
lsof -i :8080
# or
netstat -tulpn | grep 8080
```

2. Kill the process:
```bash
kill -9 <PID>
```

3. Use different port:
```bash
APP__SERVER__PORT=9000 cargo run
```

### Build Failures

**Symptoms**:
```
error[E0432]: unresolved import `crate::module`
error: failed to compile
```

**Solutions**:

1. Clean build cache:
```bash
cargo clean
```

2. Update dependencies:
```bash
cargo update
```

3. Check Rust version:
```bash
rustc --version
# Should be 1.94+
```

4. Check for syntax errors:
```bash
cargo clippy --all-targets
```

5. Verify module exports:
```bash
cat src/lib.rs
# Should export all modules
```

---

## Kubernetes Issues

{% if workload_type == "Deployment" %}
### Deployment Not Ready

**Symptoms**:
```
kubectl rollout status deployment/{{ project_name }} -n {{ project_name }}
# Shows: waiting for rollout to finish
```

**Solutions**:

1. Describe the Deployment and pods:
```bash
kubectl describe deployment {{ project_name }} -n {{ project_name }}
kubectl get pods -n {{ project_name }} -l app.kubernetes.io/name={{ project_name }}
kubectl describe pod -n {{ project_name }} -l app.kubernetes.io/name={{ project_name }}
```

2. View pod logs:
```bash
kubectl logs -f -l app.kubernetes.io/name={{ project_name }} -n {{ project_name }}
```

3. Check the ReplicaSet and events:
```bash
kubectl get rs -n {{ project_name }}
kubectl get events -n {{ project_name }} --sort-by=.lastTimestamp
```

4. Check the Service endpoints:
```bash
kubectl get svc,endpoints -n {{ project_name }}
```

5. For Ingress failures, check the controller and `ingress.className`:
```bash
kubectl describe ingress {{ project_name }} -n {{ project_name }}
kubectl logs -n ingress-nginx -l app.kubernetes.io/name=ingress-nginx --tail=100
```

{% else %}
### Knative Service Not Ready

**Symptoms**:
```
kubectl get ksvc {{ project_name }}
# Shows: Ready: False
```

**Solutions**:

1. Describe service:
```bash
kubectl describe ksvc {{ project_name }} -n {{ project_name }}
```

2. Check pod status:
```bash
kubectl get pods -n {{ project_name }} -l serving.knative.dev/service={{ project_name }}
```

3. View pod logs:
```bash
kubectl logs -f deployment/{{ project_name }} -n {{ project_name }}
```

4. Check conditions:
```bash
kubectl get ksvc {{ project_name }} -n {{ project_name }} -o jsonpath='{.status.conditions}'
```

5. Common conditions:
- `ConfigurationsReady: False` - ConfigMap/Secret missing
- `Ready: False` - Pod not running
- `RoutesReady: False` - Networking issue
{% endif %}

### ImagePullBackOff

**Symptoms**:
```
kubectl get pods
# Shows: ImagePullBackOff
```

**Solutions**:

1. Describe pod:
```bash
kubectl describe pod <pod-name> -n {{ project_name }}
```

2. Check error message:
```
Failed to pull image "{{ image_registry }}/{{ github_org }}/{{ project_name }}:latest":
rpc error: code = Unknown desc = Error pulling image: unauthorized
```

3. Verify registry credentials:
```bash
kubectl get secret registry-credentials -n {{ project_name }} -o yaml
```

4. Create registry secret:
```bash
kubectl create secret docker-registry registry-credentials \
  --docker-server={{ image_registry }} \
  --docker-username=USERNAME \
  --docker-password=PASSWORD \
  -n {{ project_name }}
```

5. Update image reference:
```bash
kubectl set image deployment/{{ project_name }} user-container={{ image_registry }}/{{ github_org }}/{{ project_name }}:latest
```

### CrashLoopBackOff

**Symptoms**:
```
kubectl get pods
# Shows: CrashLoopBackOff
```

**Solutions**:

1. View pod logs:
```bash
kubectl logs <pod-name> -n {{ project_name }}
```

2. View previous container logs:
```bash
kubectl logs <pod-name> -n {{ project_name }} --previous
```

3. Check pod events:
```bash
kubectl describe pod <pod-name> -n {{ project_name }}
```

4. Common causes:
- **OOMKilled**: Increase memory limit
- **Exit code 1**: Application error, check logs
- **Exit code 137**: Container killed, check resource limits

5. Edit resource limits:
```bash
kubectl edit deployment {{ project_name }} -n {{ project_name }}
# Increase memory/cpu limits
```

### ConfigMap or Secret Not Found

**Symptoms**:
```
Error: ConfigMap "app-config" not found
Error: Secret "app-secrets" not found
```

**Solutions**:

1. Check if ConfigMap exists:
```bash
kubectl get configmaps -n {{ project_name }}
```

2. Check if Secret exists:
```bash
kubectl get secrets -n {{ project_name }}
```

3. Create missing ConfigMap:
```bash
kubectl create configmap {{ project_name }}-config \
  --from-file=config/production.toml \
  -n {{ project_name }}
```

{% if feature_redis or feature_s3 %}
4. Create missing Secret:
```bash
kubectl create secret generic {{ project_name }}-secrets \
  {% if feature_redis %}--from-literal=redis-url='redis://redis:6379' \
  {% endif %}{% if feature_s3 %}--from-literal=aws-access-key-id='YOUR_KEY' \
  --from-literal=aws-secret-access-key='YOUR_SECRET' \
  {% endif %}
  -n {{ project_name }}
```
{% endif %}

5. Verify environment variable injection:
```bash
kubectl describe deployment {{ project_name }} -n {{ project_name }}
# Check env: section
```

---

## Runtime Errors

{% if feature_redis %}
### Redis Timeout

**Symptoms**:
```
Error: Redis connection timeout
Error: IO error: Timed out
```

**Solutions**:

1. Check Redis health:
```bash
kubectl exec -it redis-0 -n redis -- redis-cli ping
```

2. Check network connectivity:
```bash
kubectl run debug --image=busybox --rm -it --restart=Never \
  -n {{ project_name }} -- sh -c "nc -zv redis 6379"
```

3. Check Redis connection pool:
```bash
# Monitor Redis connections
redis-cli -h <redis-host> -p 6379 CLIENT LIST
```
{% endif %}

{% if feature_s3 %}

### S3 Access Denied

**Symptoms**:
```
Error: Access Denied
Error: S3 operation failed: AccessDenied
```

**Solutions**:

1. Verify AWS credentials:
```bash
echo $AWS_ACCESS_KEY_ID
echo $AWS_SECRET_ACCESS_KEY
```

2. Check credentials in Secret:
```bash
kubectl get secret {{ project_name }}-secrets -n {{ project_name }} -o yaml
```

3. Verify IAM permissions (AWS S3):
```bash
aws iam get-user-policy --user-name <user> --policy-name <policy-name>
```

4. Check S3 bucket policy:
```bash
aws s3api get-bucket-policy --bucket <bucket-name>
```

5. Verify region matches:
```bash
export APP__S3__REGION=us-east-1
```

6. Test AWS CLI:
```bash
aws s3 ls s3://<bucket-name>
```

{% endif %}

### Memory Limit Exceeded

**Symptoms**:
```
OOMKilled
Error: process killed; out of memory
```

**Solutions**:

1. Check pod resource limits:
```bash
kubectl get pod <pod-name> -n {{ project_name }} -o jsonpath='{.spec.containers[0].resources.limits}'
```

2. Increase memory limit:
```yaml
resources:
  limits:
    memory: "1Gi"  # Increased from 512Mi
```

3. Monitor memory usage:
```bash
kubectl top pod <pod-name> -n {{ project_name }}
```

4. Check for memory leaks:
```bash
# Profile memory usage
cargo flamegraph --root --no-inline
```

---

## FluxCD Issues

### GitRepository Not Syncing

**Symptoms**:
```
kubectl get gitrepository -n {{ project_name }}
# Shows: Ready: False
```

**Solutions**:

1. Describe GitRepository:
```bash
kubectl describe gitrepository {{ project_name }} -n {{ project_name }}
```

2. Check conditions:
```bash
kubectl get gitrepository {{ project_name }} -n {{ project_name }} -o jsonpath='{.status.conditions}'
```

3. Check authentication:
```bash
# Verify SSH key
ssh -T git@github.com

# Verify token
curl -H "Authorization: token <token>" https://api.github.com/user
```

4. Sync manually:
```bash
flux reconcile source git {{ project_name }} -n {{ project_name }}
```

5. Check FluxCD logs:
```bash
kubectl logs -n flux-system deployment/source-controller
```

### Kustomization Failed

**Symptoms**:
```
kubectl get kustomization -n {{ project_name }}
# Shows: Ready: False
```

**Solutions**:

1. Describe Kustomization:
```bash
kubectl describe kustomization {{ project_name }} -n {{ project_name }}
```

2. Check error message:
```bash
kubectl get kustomization {{ project_name }} -n {{ project_name }} -o yaml | grep -A 10 status
```

3. Validate Kustomization locally:
```bash
{% if env_prod %}
{% if env_prod %}
kubectl kustomize deploy/overlays/prod
{% endif %}
{% endif %}
```

4. Check syntax errors:
```bash
{% if env_prod %}
{% if env_prod %}
yamllint deploy/overlays/prod/*.yaml
{% endif %}
{% endif %}
```

5. Sync manually:
```bash
flux reconcile kustomization {{ project_name }} -n {{ project_name }}
```

6. Check FluxCD logs:
```bash
kubectl logs -n flux-system deployment/kustomize-controller
```

### Image Not Updating

**Symptoms**:
```
New image pushed but deployment not updated
```

**Solutions**:

1. Check ImageRepository:
```bash
kubectl get imagerepository {{ project_name }} -n {{ project_name }}
```

2. Check ImagePolicy:
```bash
kubectl get imagepolicy {{ project_name }} -n {{ project_name }}
```

3. Verify registry credentials:
```bash
kubectl get secret registry-credentials -n flux-system -o yaml
```

4. Check image automation status:
```bash
flux get image update {{ project_name }} -n {{ project_name }}
```

5. Manually reconcile:
```bash
flux reconcile image update {{ project_name }} -n {{ project_name }}
```

---

## Performance Issues

### Slow Response Times

**Symptoms**:
```
P95 latency > 1s
Slow request handling
```

**Solutions**:

1. Check traces in Jaeger:
```
# Navigate to: http://localhost:16686
# Filter by slow operations
```

2. Check Prometheus metrics:
```promql
histogram_quantile(0.95, sum(rate(http_request_duration_seconds_bucket[5m])) by (le))
```

3. Check CPU/Memory usage:
```bash
kubectl top pod <pod-name> -n {{ project_name }}
```

4. Check resource limits:
```bash
kubectl get pod <pod-name> -n {{ project_name }} -o jsonpath='{.spec.containers[0].resources}'
```

5. Increase resources:
```yaml
resources:
  limits:
    cpu: "1000m"  # Increased
    memory: "1Gi"
```

6. Profile with flamegraph:
```bash
cargo flamegraph
```

### High Memory Usage

**Symptoms**:
```
Pod using > 80% of memory limit
Frequent OOMKilled
```

**Solutions**:

1. Monitor memory usage:
```bash
kubectl top pod <pod-name> -n {{ project_name }}
```

2. Check for memory leaks:
```bash
# Profile with flamegraph
cargo flamegraph --root --no-inline
```

3. Increase memory limit:
```yaml
resources:
  limits:
    memory: "2Gi"  # Increased
```

4. Optimize code:
- Use references instead of cloning
- Stream large data instead of loading into memory
- Use connection pooling{% if feature_s3 %}
- Buffer S3 uploads/downloads{% endif %}

### Database Connection Pool Exhaustion

**Symptoms**:
```
Error: Connection pool exhausted
Error: Timeout acquiring connection
```

**Solutions**:

1. Check connection pool settings in `config/production.toml`.
2. Increase the pool size for the enabled dependency.
3. Check the database/storage server connection limits.
4. Monitor active connections and reduce concurrent load if needed.

---

## Debugging Techniques

### Enable Debug Logging

```bash
# Development
RUST_LOG=debug cargo run

# Kubernetes
kubectl set env deployment/{{ project_name }} RUST_LOG=debug -n {{ project_name }}

# Specific module
RUST_LOG={{ crate_name }}=debug{% if feature_redis %},redis=trace{% endif %} cargo run
```

### Capture Request/Response

```bash
# Use verbose curl
curl -v http://localhost:8080/health/live

# Capture headers
curl -I http://localhost:8080/health/live

# Capture full request/response
curl -D - http://localhost:8080/health/live -o /dev/null
```

### View Full Stack Trace

```bash
# Enable backtrace
RUST_BACKTRACE=1 cargo test

# Full backtrace
RUST_BACKTRACE=full cargo run

# In Kubernetes
kubectl set env deployment/{{ project_name }} RUST_BACKTRACE=1
```

### Port Forward for Debugging

```bash
# Forward local port to pod
kubectl port-forward <pod-name> 8080:8080 -n {{ project_name }}

# Debug locally with tools
curl http://localhost:8080/health/live
```

### Exec into Pod

```bash
# Start shell in pod
kubectl exec -it <pod-name> -n {{ project_name }} -- sh

# Check environment variables
env | grep APP

{% if feature_redis %}# Test connectivity
ping redis-0.redis.svc.cluster.local
{% endif %}```

### Check Network Connectivity

```bash
# Run debug pod
kubectl run debug --image=busybox --rm -it --restart=Never -- sh

{% if feature_redis %}# Test DNS
nslookup redis

# Test connectivity
nc -zv redis 6379
{% endif %}{% if feature_s3 %}
nc -zv s3.amazonaws.com 443
{% endif %}```

---

## Cluster Policy Conformance

Managed clusters often run admission policies (Kyverno, Gatekeeper, OPA) and default-deny network policies. A project that installs on a permissive cluster can still be rejected or silently blocked on a hardened one. These are the three most common gates and how to satisfy them.

### Pinned or digest image tags (no `:latest`)

Policies such as Kyverno's `disallow-latest-tag` reject any pod whose image uses a mutable tag like `:latest`.

Where it shows up:
- The base HelmRelease ships `services.app.image.tag: "latest"` next to a Flux `{"$imagepolicy": ...}` marker, and the Kafka DLQ `event_display` image also uses `:latest`.
- The local dev overlay uses the mutable `dev` tag.

What to do:
- Enable Flux image updates (the generated `deploy/flux/image-policy.yaml`, `image-repository.yaml`, and `image-update-automation.yaml` when `enable_image_updates` is on). On the first reconcile, `ImageUpdateAutomation` rewrites the marker to a pinned tag or digest.
- Or pin explicitly: set `spec.values.services.app.image.tag` (and the DLQ `dlq.image.tag`) to a digest (`@sha256:...`) or an immutable semver tag. A digest is the safest choice because a registry cannot move it.
- The `dev` tag is only used by the local Kind overlay, which you do not ship to a policy-enforcing cluster.

Verify:
```bash
{% if workload_type == "Deployment" %}
kubectl get deployment <service> -n <namespace> -o jsonpath='{.spec.template.spec.containers[*].image}'
{% else %}
kubectl get ksvc <service> -n <namespace> -o jsonpath='{.spec.template.spec.containers[*].image}'
{% endif %}
```

### require-pod-resources

A policy that requires every container to declare requests and limits rejects pods with no `resources` block. The template already ships:
- app {% if workload_type == "Deployment" %}Deployment{% else %}Knative Service{% endif %}: request and limits in `services.app.resources`.
- CNPG `Cluster`: pod-level `resources` (requests and limits).
- `Pooler`: a `pgbouncer` container with requests and limits.
{% if event_source_kafka and workload_type == "Knative" %}
- Kafka DLQ Knative Service: requests and limits.
{% endif %}

If a policy also caps values, patch them per environment in the overlay (a JSON6902 or strategic-merge patch on the HelmRelease `spec.values`). A missing `resources` block on an extra sidecar or init container is the usual cause when the app is admitted but a helper pod is not.

### Kyverno default-deny NetworkPolicy

A `default-deny` ingress or egress policy blocks all pod traffic until an explicit `NetworkPolicy` allows it. The symptom is subtle: pods start and probes may pass, yet requests time out (ingress blocked) or the app cannot reach its dependencies such as {% if feature_redis %}Redis, {% endif %}PostgreSQL, or Kafka (egress blocked).

Diagnose:
```bash
kubectl get networkpolicy -n <namespace>
# Readiness passes but requests fail => likely ingress default-deny
kubectl exec -it deploy/<service> -n <namespace> -- wget -qO- http://<service>.svc.cluster.local/health/live
```

Fix by adding allow policies for:
- Ingress from the Knative ingress (Kourier) namespace and from the kubelet for probes.
- Egress to {% if feature_redis %}Redis, {% endif %}PostgreSQL (or the PgBouncer pooler), the Kafka bootstrap servers, and the OTel collector on port 4317.
- DNS egress to `kube-system` on port 53.

A minimal starting point:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: <service>-allow
  namespace: <namespace>
spec:
  podSelector:
    matchLabels:
      app: <service>
  policyTypes:
    - Ingress
    - Egress
  ingress:
    - from:
        - namespaceSelector: {}   # Knative ingress and kubelet probes
  egress:
    - to:
        - namespaceSelector: {}   # enabled dependencies and OTel
```

Tighten the selectors to the exact namespaces and ports your cluster uses. Keep the OTel egress (port 4317) or telemetry silently drops.

---

## Getting Help

### Before Asking for Help

1. Check logs:
```bash
kubectl logs deployment/{{ project_name }} -n {{ project_name }}
```

2. Describe resources:
```bash
{% if workload_type == "Deployment" %}
kubectl describe deployment {{ project_name }} -n {{ project_name }}
{% else %}
kubectl describe ksvc {{ project_name }} -n {{ project_name }}
{% endif %}
kubectl describe pod <pod-name> -n {{ project_name }}
```

3. Check configuration:
```bash
kubectl get configmaps -n {{ project_name }}
kubectl get secrets -n {{ project_name }}
```

4. Search existing issues:
```
# GitHub Issues
https://github.com/your-org/{{ project_name }}/issues

# Stack Overflow
https://stackoverflow.com/search?q={{ project_name }}
```

### Collecting Diagnostic Information

```bash
# Save to file
cat > diagnostic-info.txt <<EOF
# Version
kubectl version --client

# Cluster info
kubectl cluster-info

# Workload status
{% if workload_type == "Deployment" %}
kubectl get deployment,service,pdb {{ project_name }} -n {{ project_name }} -o yaml
kubectl get pods -n {{ project_name }} -l app.kubernetes.io/name={{ project_name }} -o yaml
{% else %}
kubectl get ksvc {{ project_name }} -n {{ project_name }} -o yaml
kubectl get pods -n {{ project_name }} -l serving.knative.dev/service={{ project_name }} -o yaml
{% endif %}

# Service logs
kubectl logs deployment/{{ project_name }} -n {{ project_name }}

# FluxCD status
flux get kustomizations -n {{ project_name }}

# ConfigMaps
kubectl get configmaps -n {{ project_name }} -o yaml

# Secrets (sanitized)
kubectl get secrets -n {{ project_name }} -o yaml | grep -v password: | grep -v token:
EOF
```

### Support Channels

1. **Documentation**: Review all `docs/` directory
2. **GitHub Issues**: Create issue with diagnostic info
3. **Slack/Discord**: Ask in community channels
4. **Internal**: Contact team Slack/email

---

## Next Steps

- **Development**: See `docs/DEVELOPMENT.md`
- **Deployment**: See `docs/DEPLOYMENT.md`
- **Monitoring**: See `docs/MONITORING.md`
- **Security**: See `docs/SECURITY.md`
