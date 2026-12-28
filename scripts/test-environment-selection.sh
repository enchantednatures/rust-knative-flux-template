#!/usr/bin/env bash
#
# test-environment-selection.sh - render representative environment selections
# and assert disabled environments leave no files, dangling references, or
# prompt keys behind, and that disabled-env prompts are skipped.
#
# Usage:
#   bash scripts/test-environment-selection.sh
#
# Requires: cargo-generate >= 0.23.14, python3 (tomllib), rustfmt.
# Template-only; not shipped to generated projects.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname -- "$SCRIPT_DIR")"
TEMPLATE_PATH="${TEMPLATE_PATH:-$ROOT}"
WORKDIR="${WORKDIR:-$(mktemp -d "${TMPDIR:-/tmp}/template-envs.XXXXXX")}"
KEEP_WORKDIR="${KEEP_WORKDIR:-0}"

cleanup() {
	if [[ "$KEEP_WORKDIR" != "1" ]]; then
		rm -rf "$WORKDIR"
	else
		echo "Fixture kept at $WORKDIR"
	fi
}
trap cleanup EXIT

fail() { echo "✗ $*" >&2; exit 1; }
pass() { echo "✓ $*"; }

bash "$SCRIPT_DIR/check-cargo-generate-version.sh" >/dev/null ||
	fail "cargo-generate is missing or does not meet the template minimum"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"

mkdir -p "$WORKDIR"
TEMPLATE_SRC="$WORKDIR/template"
mkdir -p "$TEMPLATE_SRC"
tar -C "$TEMPLATE_PATH" \
	--exclude='./.git' --exclude='./target' --exclude='./generated' \
	-cf - . | tar -C "$TEMPLATE_SRC" -xf -

write_values() { # <file> <local> <dev> <staging> <prod> [extra lines...]
	local file="$1" local_env="$2" dev_env="$3" staging_env="$4" prod_env="$5"
	shift 5
	{
		cat <<EOF
[values]
project_name = "example-app"
project_author = "CI Bot <ci@github.com>"
generation_profile = "default"
template_repo_url = "https://github.com/enchantednatures/rust-knative-flux-template"
template_ref = "main"
workload_type = "Knative"
env_local = ${local_env}
env_dev = ${dev_env}
env_staging = ${staging_env}
env_prod = ${prod_env}
feature_redis = true
feature_s3 = false
feature_gravitino = false
feature_postgres = false
feature_kafka = false
feature_flagger = false
feature_gha_runner = false
feature_opencode_ci = false
feature_cluster_smoke = false
feature_grafana_dashboards = false
feature_keda = false
event_source_kafka = false
feature_cron = false
feature_kyverno_guardrails = false
enable_image_updates = false
target_namespace = "default"
manage_namespace = true
github_org = "enchantednatures"
github_repo = "rust-knative-flux-template"
default_branch = "main"
image_registry = "ghcr.io"
git_auth_secret = ""
image_pull_secret = ""
custom_domain = ""
network_policy_allow_all = false
use_default_scaling = true
EOF
		printf '%s\n' "$@"
	} >"$file"
}

render() { # <name> <values-file>
	local name="$1" values="$2"
	local dest="$WORKDIR/out-$name"
	mkdir -p "$dest"
	bash "$TEMPLATE_SRC/scripts/check-template-values.sh" --values "$values" >/dev/null ||
		fail "values file for $name failed validation"
	if ! cargo generate --path "$TEMPLATE_SRC" --name example-app \
		--values-file "$values" --destination "$dest" \
		--silent --allow-commands >"$WORKDIR/$name.log" 2>&1; then
		tail -80 "$WORKDIR/$name.log" >&2
		fail "generation failed for $name"
	fi
	printf '%s' "$dest/example-app"
}

check_project() { # <name> <project> <local> <dev> <staging> <prod>
	python3 - "$1" "$2" "$3" "$4" "$5" "$6" <<'PY'
import pathlib
import re
import sys
import tomllib

name, root, local, dev, staging, prod = sys.argv[1:7]
root = pathlib.Path(root)
local = local == "true"
dev = dev == "true"
staging = staging == "true"
prod = prod == "true"
dev_active = dev or local
any_deploy = dev_active or staging or prod
problems = []


def expect(rel, present, reason):
    actual = (root / rel).exists()
    if actual != present:
        problems.append(f"{name}: {rel} is {'present' if actual else 'absent'} ({reason})")


# Local tree.
expect("deploy/dev", local, "local env tree")
expect("scripts/dev", local, "local scripts")
expect("docs/DEVELOPMENT.md", local, "local-dev docs")

# Environment trees.
expect("deploy/overlays/dev", dev_active, "dev overlay (local implies dev)")
expect("deploy/flux/config/dev", dev_active, "dev flux config")
expect("deploy/flux/kustomization-dev.yaml", dev_active, "dev flux kustomization")
expect("deploy/overlays/staging", staging, "staging overlay")
expect("deploy/flux/config/staging", staging, "staging flux config")
expect("deploy/flux/kustomization-staging.yaml", staging, "staging flux kustomization")
expect("deploy/overlays/prod", prod, "prod overlay")
expect("deploy/flux/config/prod", prod, "prod flux config")
expect("deploy/flux/kustomization-prod.yaml", prod, "prod flux kustomization")

# Shared base/chart always remain.
for rel in ("deploy/base/helmrelease.yaml", "deploy/chart/Chart.yaml", "deploy/flux/git-repository.yaml"):
    expect(rel, True, "shared asset")

# Snapshot records the selection.
snapshot = tomllib.load((root / ".cargo-generate/values.toml").open("rb"))["values"]
for key, expected in (
    ("env_local", local),
    ("env_dev", dev),
    ("env_staging", staging),
    ("env_prod", prod),
):
    if snapshot.get(key) != expected:
        problems.append(f"{name}: snapshot {key}={snapshot.get(key)!r}, expected {expected}")

makefile = (root / "Makefile").read_text(encoding="utf-8")
if local:
    if "local-up:" not in makefile:
        problems.append(f"{name}: local-up target missing")
else:
    for target in ("local-up:", "local-down:", "dev-restart:", "dev-cluster:", "dev-test:"):
        if target in makefile:
            problems.append(f"{name}: {target} leaked with local disabled")
if not any_deploy:
    for target in ("bootstrap:", "deploy:"):
        if re.search(rf"(?m)^{re.escape(target)}", makefile):
            problems.append(f"{name}: {target} target leaked in base-only project")

# Disabled environment names must not reference generated paths/targets anywhere
# in operational files or docs (ENVIRONMENTS.md intentionally documents how to
# add an omitted environment).
disabled_tokens = []
if not local:
    disabled_tokens += [r"deploy/dev\b", r"scripts/dev\b", r"make local-up", r"make dev-"]
if not dev_active:
    disabled_tokens += [
        r"deploy/overlays/dev\b",
        r"deploy/flux/config/dev\b",
        r"deploy/flux/kustomization-dev\.yaml",
        r"make (?:bootstrap|deploy) dev",
    ]
if not staging:
    disabled_tokens += [
        r"deploy/overlays/staging\b",
        r"deploy/flux/config/staging\b",
        r"deploy/flux/kustomization-staging\.yaml",
        r"make (?:bootstrap|deploy) staging",
    ]
if not prod:
    disabled_tokens += [
        r"deploy/overlays/prod\b",
        r"deploy/flux/config/prod\b",
        r"deploy/flux/kustomization-prod\.yaml",
        r"make (?:bootstrap|deploy) (?:prod|production)",
    ]

skip = {pathlib.Path("docs/ENVIRONMENTS.md"), pathlib.Path("docs/UPGRADING.md")}
for path in root.rglob("*"):
    if not path.is_file():
        continue
    rel = path.relative_to(root)
    if rel in skip or rel.parts[0] in {"target", "generated"}:
        continue
    if path.suffix in {".png", ".jpg", ".zip", ".tgz"}:
        continue
    try:
        text = path.read_text(encoding="utf-8")
    except (UnicodeDecodeError, OSError):
        continue
    for pattern in disabled_tokens:
        if re.search(pattern, text):
            problems.append(f"{name}: {rel} references disabled environment ({pattern})")
            break

# Enabled flux configs must point at existing files.
for env, active in (("dev", dev_active), ("staging", staging), ("prod", prod)):
    if not active:
        continue
    config = root / "deploy/flux/config" / env / "kustomization.yaml"
    text = config.read_text(encoding="utf-8")
    for ref in re.findall(r"^\s*-\s+(\S+\.yaml)\s*$", text, re.MULTILINE):
        target = (config.parent / ref).resolve()
        if not target.exists():
            problems.append(f"{name}: {config.relative_to(root)} references missing {ref}")
    kust = root / "deploy/flux" / f"kustomization-{env}.yaml"
    text = kust.read_text(encoding="utf-8")
    match = re.search(r"^\s*path:\s*\./(deploy/overlays/\S+)\s*$", text, re.MULTILINE)
    if not match or not (root / match.group(1)).is_dir():
        problems.append(f"{name}: {kust.relative_to(root)} path is missing")
    overlay = root / "deploy/overlays" / env / "kustomization.yaml"
    if not overlay.is_file():
        problems.append(f"{name}: missing overlay {overlay.relative_to(root)}")

if problems:
    for problem in problems:
        print(f"✗ {problem}", file=sys.stderr)
    sys.exit(1)
print(f"✓ {name}: environment selection rendered cleanly")
PY
}

# 1. All environments enabled.
V="$WORKDIR/all.toml"
write_values "$V" true true true true
P="$(render all "$V")"
check_project all "$P" true true true true

# 2. Local disabled (deploy environments remain).
V="$WORKDIR/no-local.toml"
write_values "$V" false true true true
P="$(render no-local "$V")"
check_project no-local "$P" false true true true
[[ ! -e "$P/deploy/dev" ]] || fail "no-local still has deploy/dev"
pass "no-local omits Kind tooling"

# 3. Staging and prod omitted (local + dev remain).
V="$WORKDIR/no-staging-prod.toml"
write_values "$V" true true false false
P="$(render no-staging-prod "$V")"
check_project no-staging-prod "$P" true true false false

# 4. Deploy-only (no local, staging omitted, dev+prod enabled) with scaling
# prompts off: disabled-env scaling placeholders must be absent from snapshot.
V="$WORKDIR/deploy-only.toml"
write_values "$V" false true false true
sed -i 's/^use_default_scaling = true$/use_default_scaling = false/' "$V"
sed -i 's/^feature_cluster_smoke = false$/feature_cluster_smoke = true/' "$V"
cat >>"$V" <<'EOF'
smoke_environment = "staging"
base_min_scale = "1"
base_max_scale = "10"
base_target = "100"
base_cpu_request = "100m"
base_cpu_limit = "500m"
base_memory_request = "64Mi"
base_memory_limit = "256Mi"
dev_min_scale = "0"
dev_max_scale = "3"
dev_cpu_request = "100m"
dev_cpu_limit = "500m"
dev_memory_request = "64Mi"
dev_memory_limit = "256Mi"
prod_min_scale = "2"
prod_max_scale = "20"
prod_cpu_request = "250m"
prod_cpu_limit = "1000m"
prod_memory_request = "256Mi"
prod_memory_limit = "512Mi"
EOF
P="$(render deploy-only "$V")"
check_project deploy-only "$P" false true false true
if grep -q '^staging_min_scale = ' "$P/.cargo-generate/values.toml"; then
	fail "disabled staging scaling placeholder was recorded"
fi
if [[ -e "$P/.github/workflows/smoke-deploy.yaml" ]]; then
	fail "smoke workflow rendered for a disabled staging environment"
fi
pass "disabled-environment prompts are skipped"

# Snapshot round-trip for a non-default selection (disabled staging + scaling
# placeholders skipped + local disabled).
RT="$WORKDIR/out-deploy-only-roundtrip"
mkdir -p "$RT"
if ! cargo generate --path "$TEMPLATE_SRC" --name example-app \
	--values-file "$P/.cargo-generate/values.toml" \
	--destination "$RT" --silent --allow-commands \
	>"$WORKDIR/deploy-only-roundtrip.log" 2>&1; then
	tail -80 "$WORKDIR/deploy-only-roundtrip.log" >&2
	fail "snapshot round-trip failed for non-default environment selection"
fi
diff -r --exclude=.git --exclude=target --exclude=Cargo.lock \
	"$P" "$RT/example-app" >/dev/null ||
	fail "snapshot did not reproduce the non-default environment selection"
pass "environment selection snapshot round-trips"

# 5. Local implies dev even when env_dev=false.
V="$WORKDIR/local-implies-dev.toml"
write_values "$V" true false false false
P="$(render local-implies-dev "$V")"
check_project local-implies-dev "$P" true false false false
[[ -d "$P/deploy/overlays/dev" ]] || fail "local did not imply dev overlay"
[[ ! -e "$P/deploy/overlays/staging" && ! -e "$P/deploy/overlays/prod" ]] ||
	fail "local-only selection leaked staging/prod"
pass "local implies dev and no deploy-only env leaks"

# 5b. Minimal generation profile with local/staging/prod disabled (minimal
# deploy-only surface).
V="$WORKDIR/minimal-deploy-only.toml"
write_values "$V" false true false false
sed -i 's/^generation_profile = "default"$/generation_profile = "minimal"/' "$V"
P="$(render minimal-deploy-only "$V")"
check_project minimal-deploy-only "$P" false true false false
[[ -e "$P/README.md" && ! -e "$P/benches" ]] || fail "minimal profile surface mismatch"
pass "minimal deploy-only project renders cleanly"

# 5c. Feature-enabled deploy-only project (postgres + S3 + Kafka + Flagger +
# monitoring/guardrails) exercises feature-gated docs and manifests for
# disabled local/staging/prod environments.
V="$WORKDIR/features-deploy-dev.toml"
write_values "$V" false true false false
sed -i 's/^feature_s3 = false$/feature_s3 = true/' "$V"
sed -i 's/^feature_postgres = false$/feature_postgres = true/' "$V"
sed -i 's/^feature_kafka = false$/feature_kafka = true/' "$V"
sed -i 's/^event_source_kafka = false$/event_source_kafka = true/' "$V"
sed -i 's/^feature_flagger = false$/feature_flagger = true/' "$V"
sed -i 's/^feature_keda = false$/feature_keda = true/' "$V"
sed -i 's/^feature_grafana_dashboards = false$/feature_grafana_dashboards = true/' "$V"
sed -i 's/^feature_kyverno_guardrails = false$/feature_kyverno_guardrails = true/' "$V"
cat >>"$V" <<'EOF'
postgres_version = "18"
postgres_pooler = true
postgres_storage_class = "standard"
backup_schedule = "0 2 * * *"
barman_plugin_installed = false
postgres_pooler_instances_dev = "1"
postgres_instances_dev = "1"
backup_retention_dev = "7"
ceph_rgw_endpoint_dev = "http://rook-ceph-rgw-ceph-objectstore.rook-ceph.svc:80"
ceph_bucket_storage_class = "ceph-bucket"
kafka_topic = "events"
kafka_source_topic = ""
kafka_publish_topic = ""
kafka_consumer_group = "events-consumers"
kafka_managed_cluster = false
kafka_managed_provider = "redpanda"
keda_min_scale = "1"
keda_max_scale = "10"
keda_lag_threshold = "100"
kafka_broker_url = "kafka.kafka.svc.cluster.local:9092"
kafka_event_name = "com.example.event.published"
canary_success_rate_threshold = "99"
canary_latency_threshold_ms = "500"
flagger_operator_metrics_server = "http://prometheus.observability.svc.cluster.local:9090"
flagger_load_tester_namespace = "flagger-system"
flagger_load_tester_service_name = "k6-loadtester"
flagger_load_tester_scheme = "http"
flagger_load_tester_port = "80"
flagger_load_tester_path = "/launch-test"
flagger_load_test_smoke_path = "/health/live"
flagger_load_test_path = "/health/live"
flagger_load_test_smoke_timeout = "1m"
flagger_load_test_timeout = "5m"
kyverno_scaling_api_version = "policies.kyverno.io/v1"
kyverno_scaling_enforcement = "Deny"
EOF
P="$(render features-deploy-dev "$V")"
check_project features-deploy-dev "$P" false true false false
[[ -f "$P/docs/POSTGRES.md" && -f "$P/docs/STORAGE.md" && -f "$P/docs/FLAGGER.md" ]] ||
	fail "feature-enabled docs missing from feature deploy-only project"
pass "feature-enabled deploy-only project renders without disabled-env references"

# 6. Base-only (no environment at all) still renders shared assets.
V="$WORKDIR/base-only.toml"
write_values "$V" false false false false
P="$(render base-only "$V")"
check_project base-only "$P" false false false false
[[ -e "$P/deploy/base/helmrelease.yaml" ]] || fail "base-only lost deploy/base"
pass "base-only project renders without dangling Flux/Make wiring"

# 7. add-service honors disabled environments and records the selection.
V="$WORKDIR/add-service.toml"
write_values "$V" false true false true
P="$(render add-service "$V")"
(
	cd "$P"
	TEMPLATE_GIT_URL="$TEMPLATE_SRC" \
		bash scripts/add-service.sh --name orders-api >"$WORKDIR/add-service.log" 2>&1
) || {
	tail -80 "$WORKDIR/add-service.log" >&2
	fail "add-service failed in project without local/staging environments"
}
SVC="$P/services/orders-api"
[[ -d "$SVC/deploy/overlays/dev" && -d "$SVC/deploy/overlays/prod" ]] ||
	fail "add-service missing enabled service overlays"
[[ ! -e "$SVC/deploy/overlays/staging" ]] ||
	fail "add-service generated a staging overlay for a disabled environment"
grep -q '^env_staging = false$' "$SVC/.cargo-generate/values.toml" ||
	fail "service snapshot did not record env_staging=false"
for key in target_namespace_staging kafka_bootstrap_servers_staging canary_prometheus_url_staging; do
	if grep -q "^${key} = " "$SVC/.cargo-generate/values.toml"; then
		fail "service snapshot recorded disabled-environment key ${key}"
	fi
done
for f in "$P/deploy/overlays/dev/kustomization.yaml" "$P/deploy/overlays/prod/kustomization.yaml"; do
	grep -qF "services/orders-api/deploy/overlays/$(basename "$(dirname "$f")")" "$f" ||
		fail "service not registered in $f"
done
pass "add-service respects disabled environments"

echo
echo "✓ environment selection renders cleanly for all representative combinations"
