#!/usr/bin/env bash
#
# collision-safety.sh - regression tests for add-service.sh resource-name
# collision detection (issue #256).
#
# Covers:
#   1. refusing a planned service name that collides with an existing manifest
#      in the platform deploy tree (the new service's own planned resource);
#   2. refusing a collision with a manifest inside an existing added service's
#      deploy subtree;
#   3. refusing a derived Flux ImageRepository/ImagePolicy name collision when
#      image updates are enabled;
#   4. refusing when services/<slug>/ already contains an existing service;
#   5. allowing a deliberate --force dry-run with a pruning warning;
#   6. allowing a non-colliding service name.
#
# Usage:
#   bash tests/add-service/collision-safety.sh
#
# Requires: bash, yq (mikefarah v4). No cluster, cargo, or network is used.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd)"

if ! command -v yq >/dev/null 2>&1; then
	echo "SKIP: yq (mikefarah v4) is required for add-service collision tests" >&2
	exit 0
fi

FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/add-service-collisions.XXXXXX")"
cleanup() {
	rm -rf "$FIXTURE"
}
trap cleanup EXIT

PASS=0
FAIL=0
pass() { printf 'PASS %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

mkdir -p \
	"$FIXTURE/scripts" \
	"$FIXTURE/deploy/base" \
	"$FIXTURE/deploy/flux" \
	"$FIXTURE/deploy/overlays/dev" \
	"$FIXTURE/deploy/overlays/staging" \
	"$FIXTURE/deploy/overlays/prod" \
	"$FIXTURE/services/payments-api/deploy/base"

cp "$ROOT/scripts/add-service.sh" "$FIXTURE/scripts/add-service.sh"
chmod +x "$FIXTURE/scripts/add-service.sh"

cat >"$FIXTURE/Cargo.toml" <<'EOF'
[package]
name = "demo-app"
version = "0.1.0"
edition = "2021"

[workspace]
members = []
EOF

cat >"$FIXTURE/scripts/service-template.env" <<'EOF'
TEMPLATE_REPO_URL=https://example.com/example/service-template.git
TEMPLATE_REF=main
EOF

cat >"$FIXTURE/deploy/base/helmrelease.yaml" <<'EOF'
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: demo-app
  namespace: demo-app-dev
spec:
  values:
    global:
      fullnameOverride: demo-app
    services:
      app:
        image:
          repository: ghcr.io/acme/demo-app
EOF

# Existing root-level resource with a colliding name.
cat >"$FIXTURE/deploy/base/legacy-processor.yaml" <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: orders-api
  namespace: demo-app-dev
EOF

# Existing Flux image resource whose derived new-service name collides.
cat >"$FIXTURE/deploy/base/inventory-flux.yaml" <<'EOF'
apiVersion: image.toolkit.fluxcd.io/v1beta2
kind: ImageRepository
metadata:
  name: demo-app-inventory-api
  namespace: flux-system
EOF

cat >"$FIXTURE/deploy/flux/image-policy.yaml" <<'EOF'
apiVersion: image.toolkit.fluxcd.io/v1beta2
kind: ImagePolicy
metadata:
  name: demo-app
  namespace: flux-system
EOF

# Existing added service with its own manifests and a colliding resource name.
cat >"$FIXTURE/services/payments-api/deploy/base/helmrelease.yaml" <<'EOF'
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: payments-api
spec:
  values:
    global:
      fullnameOverride: payments-api
EOF

cat >"$FIXTURE/services/payments-api/deploy/base/worker.yaml" <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: worker-api
  namespace: demo-app-dev
EOF

for env in dev staging prod; do
	cat >"$FIXTURE/deploy/overlays/$env/kustomization.yaml" <<EOF
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: demo-app-${env}
resources: []
EOF
done

LAST_RC=0
LAST_OUT=""
run_add_service() {
	local out
	set +e
	out="$(cd "$FIXTURE" && bash scripts/add-service.sh "$@" 2>&1)"
	LAST_RC=$?
	set -e
	LAST_OUT="$out"
}

assert_refused_collision() {
	local label="$1" expected_name="$2"
	if (( LAST_RC != 0 )); then
		if grep -q "resource-name collision" <<<"$LAST_OUT" &&
			grep -q -- "--force" <<<"$LAST_OUT" &&
			grep -q "prun" <<<"$LAST_OUT" &&
			grep -qF "$expected_name" <<<"$LAST_OUT"; then
			pass "$label"
		else
			fail "$label (missing collision/prune guidance for $expected_name)"
			printf '%s\n' "$LAST_OUT" >&2
		fi
	else
		fail "$label (expected non-zero exit)"
		printf '%s\n' "$LAST_OUT" >&2
	fi
}

# 1. New service's planned slug collides with an existing root manifest.
run_add_service --name orders-api --dry-run
assert_refused_collision "refuses collision with existing platform manifest" "orders-api"

# 2. New service's planned slug collides with an existing added service manifest.
run_add_service --name worker-api --dry-run
assert_refused_collision "refuses collision with existing service manifest" "worker-api"

# 3. Derived Flux ImageRepository/ImagePolicy name collides.
run_add_service --name inventory-api --dry-run
assert_refused_collision "refuses derived image-update name collision" "demo-app-inventory-api"

# 4. Existing service directory/slug is a collision.
run_add_service --name payments-api --dry-run
assert_refused_collision "refuses existing service directory collision" "services/payments-api"

# 5. --force proceeds deliberately and warns about pruning.
run_add_service --name orders-api --dry-run --force
if (( LAST_RC == 0 )) && grep -q "may be pruned" <<<"$LAST_OUT" && grep -q -- "--force" <<<"$LAST_OUT"; then
	pass "allows deliberate --force with pruning warning"
else
	fail "force override did not warn and continue"
	printf '%s\n' "$LAST_OUT" >&2
fi

# 6. A non-colliding slug succeeds and reports no collisions.
run_add_service --name billing-api --dry-run
if (( LAST_RC == 0 )) && grep -q "No resource-name collisions detected" <<<"$LAST_OUT"; then
	pass "allows non-colliding service name"
else
	fail "non-colliding service name was rejected or reported a collision"
	printf '%s\n' "$LAST_OUT" >&2
fi

printf '\nTOTAL pass=%s fail=%s\n' "$PASS" "$FAIL"
if (( FAIL != 0 )); then
	exit 1
fi
