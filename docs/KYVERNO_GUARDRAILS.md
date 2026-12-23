# Kyverno Scaling Guardrails

This project was generated with `feature_kyverno_guardrails=true`. The app
chart (`ksvc`) renders Kyverno
[`NamespacedValidatingPolicy`](https://kyverno.io/docs/policy-types/validating-policy/)
CRs into the release namespace, and Kyverno enforces them at admission time.

This is unrelated to image signature verification (#132) and to the Redpanda
tuning exception in `deploy/kyverno/policyexception.yaml`; those cover a
different policy surface.

## What is rendered

`kyverno.enabled` and `kyverno.scaling.enabled` are set in the base
HelmRelease (`deploy/base/helmrelease.yaml`). The chart emits three policies,
each named `<project>-scaling-*` in the release namespace:

| Policy | Matches | Rejects |
| --- | --- | --- |
| `<project>-scaling-knative` | `serving.knative.dev/v1` `Service` (`CREATE`, `UPDATE`) | non-integer `autoscaling.knative.dev/{min-scale,max-scale,target}` annotations, `min-scale > max-scale`, `max-scale < 1`, `target < 1`, negative `containerConcurrency`, `timeoutSeconds < 1` |
| `<project>-scaling-cnpg` | `postgresql.cnpg.io/v1` `Cluster` | `spec.instances` outside `1..16` |
| `<project>-scaling-dragonfly` | `dragonflydb.io/v1alpha1` `Dragonfly` | `spec.replicas` outside `1..16`; `pdb.minAvailable > replicas`; negative `pdb.maxUnavailable` |

All three set `spec.failurePolicy: Fail`, so the Kyverno admission webhook must
be healthy before workloads are applied. The CNPG policy is inert when
`feature_postgres=false`, and the Knative policy is inert when
`workload_type=Deployment` (a Deployment has no Knative Service to match).

## Generate-time prompts

| Placeholder | Default | Meaning |
| --- | --- | --- |
| `feature_kyverno_guardrails` | `false` | Render the policies |
| `kyverno_scaling_api_version` | `policies.kyverno.io/v1` | Policy `apiVersion` |
| `kyverno_scaling_enforcement` | `Deny` | `validationActions` entry |

`policies.kyverno.io/v1beta1` exists from Kyverno 1.16; the `v1` surface needs
Kyverno 1.17 or newer. Confirm the cluster's Kyverno version with:

```bash
kubectl get crd namespacedvalidatingpolicies.policies.kyverno.io \
  -o jsonpath='{.spec.versions[*].name}{"\n"}'
```

The generated values are visible without a cluster:

```bash
{% if env_dev or env_local %}
{% if env_dev or env_local %}
kubectl kustomize deploy/overlays/dev \
{% endif %}
{% endif %}
  | yq 'select(.kind == "HelmRelease") | .spec.values.kyverno'
```

`deploy/chart` depends on `ksvc`; if your cluster's Kyverno only serves the
`v1beta1` CRD version, set the prompt (or patch the HelmRelease value) to
`policies.kyverno.io/v1beta1`.

## Audit vs Deny

`validationActions` accepts `Deny` and/or `Audit`:

- **`Deny`** (default) fails the admission request. Bad scale values never reach
  the cluster, but a broken policy or an unavailable Kyverno webhook blocks
  every matching `kubectl apply`, Flux reconciliation, and Helm install.
- **`Audit`** admits the object and records a PolicyReport entry. Safe for
  rolling a new guardrail out to an existing cluster: watch violations before
  switching to `Deny`. There is no enforcement while the action is `Audit`.

A common migration sequence is `Audit` on staging for a release, confirm the
reports are clean, then set `Deny`. Toggle it at any time by editing
`validationActions` in the HelmRelease (one entry, `Deny` or `Audit`; the chart
schema requires at least one) and letting Flux reconcile.

## Local development (Kind)

{% if env_local %}
{% if env_local %}
Kind has no Kyverno, so `make local-up` installs it before deploying the app
{% endif %}
{% endif %}
when the feature is enabled. The install step is also available on its own:

```bash
{% if env_local %}
{% if env_local %}
make dev-kyverno
{% endif %}
{% endif %}
```

{% if env_local %}
{% if env_local %}
`scripts/dev/install-kyverno.sh` applies the pinned upstream `install.yaml`
{% endif %}
{% endif %}
(Kyverno 1.20.0 by default), waits for the NamespacedValidatingPolicy CRD and
the admission controller, and is safe to re-run. Override the version on the
{% if env_local %}
{% if env_local %}
command line, e.g. `KYVERNO_VERSION=1.16.1 make dev-kyverno` (pair it with the
{% endif %}
{% endif %}
`v1beta1` policy apiVersion).

The dev overlay keeps the policies: only the app image, scaling, resources, and
environment are patched.

## Verify the guardrails

{% if env_local %}
{% if env_local %}
After `make dev-deploy` (and Kyverno is running), wait for the policies to be
{% endif %}
{% endif %}
ready:

```bash
kubectl get namespacedvalidatingpolicies -n <namespace>

# NamespacedValidatingPolicy exposes readiness at status.conditionStatus.ready
# (there is no status.conditions), so poll it instead of `kubectl wait`.
ready=""
for _ in $(seq 1 90); do
  ready=$(kubectl get namespacedvalidatingpolicy/<project>-scaling-knative \
    -n <namespace> -o jsonpath='{.status.conditionStatus.ready}' 2>/dev/null || true)
  [ "$ready" = "true" ] && break
  sleep 2
done
[ "$ready" = "true" ] || { echo "policy not ready"; exit 1; }
```

An invalid Knative scale value is rejected. Knative accepts `max-scale: "0"`
(unlimited), but the policy requires `max-scale >= 1` when the annotation is
set, so the denial comes from Kyverno rather than Knative:

```bash
kubectl apply -n <namespace> -f - <<'EOF'
apiVersion: serving.knative.dev/v1
kind: Service
metadata:
  name: guardrail-invalid
spec:
  template:
    metadata:
      annotations:
        autoscaling.knative.dev/min-scale: "0"
        autoscaling.knative.dev/max-scale: "0"
    spec:
      containers:
        - image: ghcr.io/example/guardrail
EOF
# Error from server: ... max-scale annotation must be an integer >= 1
```

A valid range is admitted:

```bash
kubectl apply -n <namespace> -f - <<'EOF'
apiVersion: serving.knative.dev/v1
kind: Service
metadata:
  name: guardrail-valid
spec:
  template:
    metadata:
      annotations:
        autoscaling.knative.dev/min-scale: "0"
        autoscaling.knative.dev/max-scale: "3"
    spec:
      containers:
        - image: ghcr.io/example/guardrail
EOF
kubectl delete ksvc/guardrail-valid -n <namespace>
```

The same pattern applies to a CNPG `Cluster` (`instances: 17` is denied,
`instances: 2` is admitted) when `feature_postgres=true`.

## Operational notes

- Policies are namespace-scoped to the release namespace; other namespaces are
  unaffected.
- `failurePolicy: Fail` makes Kyverno a hard dependency of every matching
  apply. Keep Kyverno highly available before using `Deny` in production.
- If Kyverno is uninstalled, the HelmRelease's policy resources disappear on
  the next reconcile; remove `kyverno` from the values first (or delete the
  release) if the CRDs are gone, otherwise Helm fails to delete them.
{% if env_local %}
{% if env_local %}
- `make local-down` destroys the Kind cluster and therefore the local Kyverno
{% endif %}
{% endif %}
  install too.
