#!/usr/bin/env bash
#
# test-namespace-isolation.sh - regression test for issue #262.
#
# The app overlays avoid a global Kustomize `namespace:` transformer: every
# app-scoped resource carries an explicit namespace so cross-namespace
# resources (notably RBAC intended for flux-system) keep the namespace written
# in their manifest. This test generates a project with a non-default target
# namespace, adds a flux-system Role/RoleBinding to the root template, adds a
# service via scripts/add-service.sh, adds another flux-system Role/RoleBinding
# through the service overlay, renders all overlays, and asserts namespaces.
#
# Usage:
#   bash scripts/test-namespace-isolation.sh
#
# Environment:
#   TEMPLATE_PATH   Template root under test (default: this repository)
#   WORKDIR         Fixture directory (default: mktemp under /tmp)
#   KEEP_WORKDIR=1  Keep the fixture directory after the run
#
# Requires: bash, cargo, cargo-generate >= 0.23.14, kubectl (kustomize), yq v4,
# python3 with PyYAML, rustfmt/cargo-fmt. Template-only; not shipped.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname -- "$SCRIPT_DIR")"
TEMPLATE_PATH="${TEMPLATE_PATH:-$ROOT}"
KEEP_WORKDIR="${KEEP_WORKDIR:-0}"
TARGET_NS="app-ns"

if [[ -z "${WORKDIR:-}" ]]; then
	WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/namespace-isolation.XXXXXX")"
fi
mkdir -p "$WORKDIR"

cleanup() {
	if [[ "$KEEP_WORKDIR" != "1" ]]; then
		rm -rf "$WORKDIR"
	else
		echo "Fixture kept at $WORKDIR"
	fi
}
trap cleanup EXIT

fail() {
	echo "FAIL: $*" >&2
	exit 1
}
pass() { echo "PASS: $*"; }
have() { command -v "$1" >/dev/null 2>&1; }

have cargo || fail "cargo is required"
cargo generate --version >/dev/null 2>&1 || fail "cargo-generate >= 0.23.14 is required"
if have kubectl; then
	KUSTOMIZE=(kubectl kustomize)
elif have kustomize; then
	KUSTOMIZE=(kustomize build)
else
	fail "kubectl or kustomize is required"
fi
have yq || fail "yq v4 is required"
have python3 || fail "python3 is required"
python3 -c 'import yaml' >/dev/null 2>&1 || fail "python3 PyYAML is required"
have cargo-fmt || have rustfmt || fail "rustfmt/cargo-fmt is required"

# Snapshot the template, dropping this harness so cargo-generate never parses
# it as template content.
TEMPLATE_SRC="$WORKDIR/template"
mkdir -p "$TEMPLATE_SRC"
tar -C "$TEMPLATE_PATH" \
	--exclude='./.git' --exclude='./target' --exclude='./generated' \
	--exclude='./scripts/test-namespace-isolation.sh' \
	-cf - . | tar -C "$TEMPLATE_SRC" -xf -

VALUES="$WORKDIR/values.toml"
sed \
	-e 's/^project_name = "test-app-full"$/project_name = "ns-isolation"/' \
	-e "s/^target_namespace = \"default\"$/target_namespace = \"${TARGET_NS}\"/" \
	"$TEMPLATE_SRC/ci/template-values-full.toml" >"$VALUES"
grep -q "^target_namespace = \"${TARGET_NS}\"$" "$VALUES" \
	|| fail "failed to set target_namespace in values fixture"
grep -q '^project_name = "ns-isolation"$' "$VALUES" \
	|| fail "failed to set project_name in values fixture"

GEN_DIR="$WORKDIR/generated"
PROJECT="$GEN_DIR/ns-isolation"
mkdir -p "$PROJECT"
if ! cargo generate --path "$TEMPLATE_SRC" --name ns-isolation --init \
	--values-file "$VALUES" --destination "$PROJECT" \
	--silent --allow-commands >"$WORKDIR/generate.log" 2>&1; then
	tail -40 "$WORKDIR/generate.log" >&2
	fail "project generation failed"
fi
[[ -d "$PROJECT/deploy" ]] || fail "generated project not found at $PROJECT"
pass "generated project targeting namespace $TARGET_NS"

# 1. Cross-namespace RBAC in the root base kustomization (flows through all
# overlays that previously applied the global namespace transformer).
cat >"$PROJECT/deploy/base/flux-rbac.yaml" <<'YAML'
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: ns-test-flux-role
  namespace: flux-system
rules:
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["get", "list"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ns-test-flux-binding
  namespace: flux-system
subjects:
  - kind: ServiceAccount
    name: ns-test-sa
    namespace: flux-system
roleRef:
  kind: Role
  name: ns-test-flux-role
  apiGroup: rbac.authorization.k8s.io
YAML
python3 - "$PROJECT/deploy/base/kustomization.yaml" <<'PY'
import sys
base_ks = sys.argv[1]
text = open(base_ks, encoding="utf-8").read()
assert "  - flux-rbac.yaml" not in text
if "resources:\n" not in text:
    raise SystemExit("base kustomization has no resources list")
text = text.replace("resources:\n", "resources:\n  - flux-rbac.yaml\n", 1)
open(base_ks, "w", encoding="utf-8").write(text)
PY
pass "added flux-system Role/RoleBinding to deploy/base"

# 2. Generate a service with add-service.sh; its namespace detection must use
# the explicit base HelmRelease namespace (non-default target).
(
	cd "$PROJECT"
	TEMPLATE_GIT_URL="$TEMPLATE_SRC" bash scripts/add-service.sh \
		--name orders-api --postgres --no-s3 --no-kafka-publish \
		--no-kafka-source --no-flagger --workload knative --force \
		>"$WORKDIR/add-service.log" 2>&1
) || {
	tail -60 "$WORKDIR/add-service.log" >&2
	fail "add-service.sh failed"
}
SERVICE_DIR="$PROJECT/services/orders-api/deploy"
[[ -f "$SERVICE_DIR/base/helmrelease.yaml" ]] || fail "add-service did not create service base"

# Cross-namespace RBAC inside the service dev overlay itself.
for env in dev staging prod; do
	overlay="$SERVICE_DIR/overlays/$env"
	cat >"$overlay/flux-rbac.yaml" <<'YAML'
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: svc-flux-role
  namespace: flux-system
rules:
  - apiGroups: [""]
    resources: ["secrets"]
    verbs: ["get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: svc-flux-binding
  namespace: flux-system
subjects:
  - kind: ServiceAccount
    name: svc-flux-sa
    namespace: flux-system
roleRef:
  kind: Role
  name: svc-flux-role
  apiGroup: rbac.authorization.k8s.io
YAML
	python3 - "$overlay/kustomization.yaml" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read()
assert "  - flux-rbac.yaml" not in text, path
needle = "resources:\n"
if needle not in text:
    raise SystemExit(f"{path}: no resources list")
text = text.replace(needle, needle + "  - flux-rbac.yaml\n", 1)
open(path, "w", encoding="utf-8").write(text)
PY
done
pass "add-service generated service overlays and added service-level flux-system RBAC"

# 3. Render each root overlay and verify namespace placement.
for env in dev staging prod; do
	out="$WORKDIR/overlay-$env.yaml"
	"${KUSTOMIZE[@]}" "$PROJECT/deploy/overlays/$env" >"$out"
	python3 - "$out" "$TARGET_NS" "$env" <<'PY'
import sys
import yaml

path, target_ns, env = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, encoding="utf-8") as handle:
    docs = [d for d in yaml.safe_load_all(handle) if isinstance(d, dict) and d]

def find(kind, name):
    matches = [
        d for d in docs
        if d.get("kind") == kind and (d.get("metadata") or {}).get("name") == name
    ]
    assert len(matches) == 1, f"{env}: expected one {kind}/{name}, got {len(matches)}"
    return matches[0]

for kind, name in (
    ("Role", "ns-test-flux-role"),
    ("RoleBinding", "ns-test-flux-binding"),
    ("Role", "svc-flux-role"),
    ("RoleBinding", "svc-flux-binding"),
):
    doc = find(kind, name)
    ns = (doc.get("metadata") or {}).get("namespace")
    assert ns == "flux-system", f"{env}: {kind}/{name} namespace is {ns!r}, expected flux-system"
    if kind == "RoleBinding":
        for subject in doc.get("subjects") or []:
            sns = subject.get("namespace")
            assert sns == "flux-system", (
                f"{env}: {kind}/{name} subject namespace is {sns!r}, expected flux-system"
            )

app_expected = [
    ("HelmRelease", "ns-isolation"),
    ("HelmRelease", "orders-api"),
    ("Database", "orders-api"),
    ("Cluster", "ns-isolation-postgres"),
    ("ObjectStore", "ns-isolation-postgres-backup-store"),
    ("ScheduledBackup", "ns-isolation-postgres-backup"),
    # The Canary itself is rendered by the ksvc chart from the HelmRelease
    # values; the overlay component only supplies the custom MetricTemplate.
    ("MetricTemplate", "custom-metric"),
]
if env == "dev":
    app_expected.append(("Pooler", "ns-isolation-postgres-rw-pooler"))
for kind, name in app_expected:
    doc = find(kind, name)
    ns = (doc.get("metadata") or {}).get("namespace")
    assert ns == target_ns, f"{env}: {kind}/{name} namespace is {ns!r}, expected {target_ns}"

dashboards = [
    d for d in docs
    if d.get("kind") == "ConfigMap"
    and (d.get("metadata") or {}).get("labels", {}).get("grafana_dashboard") == "1"
]
assert len(dashboards) == 1, f"{env}: expected one Grafana dashboard ConfigMap"
dns = (dashboards[0].get("metadata") or {}).get("namespace")
assert dns == target_ns, f"{env}: dashboard ConfigMap namespace is {dns!r}, expected {target_ns}"

print(f"{env}: cross-namespace RBAC stayed in flux-system; app resources stayed in {target_ns}")
PY
done

echo
echo "✓ namespace isolation regression test passed"
