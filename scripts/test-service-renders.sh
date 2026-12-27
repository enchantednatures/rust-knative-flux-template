#!/usr/bin/env bash
#
# test-service-renders.sh - render matrix for the thin service sub-template.
#
# Generates a platform project plus services from the LOCAL service-template
# (no cluster, no network beyond the pinned ksvc chart pull), renders each
# service's overlays with `kubectl kustomize` (default load restrictor) and the
# chart-owned resources with `helm template --kube-version 1.32.0`, then asserts
# the workload, infrastructure-reuse and limitation contracts from Todo 14/22.
#
# Usage:
#   bash scripts/test-service-renders.sh
#
# Environment:
#   TEMPLATE_PATH     Local service-template directory (default: <repo>/service-template)
#   PLATFORM_TEMPLATE Platform template root (default: <repo>)
#   WORKDIR           Fixture directory (default: mktemp under /tmp)
#   KEEP_WORKDIR=1    Keep the fixture directory after the run
#
# Requires: bash, cargo-generate >= 0.23.14, helm, kubectl (kustomize), yq v4,
# python3 with PyYAML. No Kubernetes cluster is contacted.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname -- "$SCRIPT_DIR")"
TEMPLATE_PATH="${TEMPLATE_PATH:-$ROOT/service-template}"
PLATFORM_TEMPLATE="${PLATFORM_TEMPLATE:-$ROOT}"
KEEP_WORKDIR="${KEEP_WORKDIR:-0}"

if [[ -z "${WORKDIR:-}" ]]; then
	WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/service-renders.XXXXXX")"
fi
mkdir -p "$WORKDIR"

cleanup() {
	if [[ "$KEEP_WORKDIR" != "1" ]]; then
		rm -rf "$WORKDIR"
	fi
}
trap cleanup EXIT

PASS=0
FAIL=0
VARIANTS=0

pass() { printf 'PASS %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# ── Preconditions ─────────────────────────────────────────────────────────
have cargo || die "cargo is required"
have helm || die "helm is required"
have kubectl || die "kubectl is required"
have python3 || die "python3 is required"
have yq || die "yq (mikefarah v4) is required"
have tar || die "tar is required"
bash "$SCRIPT_DIR/check-cargo-generate-version.sh" ||
	die "cargo-generate is missing or does not meet the template minimum"
python3 -c 'import yaml' >/dev/null 2>&1 || die "python3 PyYAML is required"
[[ -f "$TEMPLATE_PATH/cargo-generate.toml" ]] || die "service-template not found at $TEMPLATE_PATH"
[[ -f "$PLATFORM_TEMPLATE/cargo-generate.toml" ]] || die "platform template not found at $PLATFORM_TEMPLATE"

IMAGE_REGISTRY="ghcr.io"
GITHUB_ORG="enchantednatures"
KAFKA_DEV="kafka.kafka-dev.svc.cluster.local:9092"
KAFKA_STAGING="kafka.staging.svc.cluster.local:9093"
KAFKA_PROD="kafka.prod.svc.cluster.local:9094"
PROM_DEV="http://prometheus.dev.svc.cluster.local:9090"
PROM_STAGING="http://prometheus.staging.svc.cluster.local:9090"
PROM_PROD="http://prometheus.prod.svc.cluster.local:9090"

mkdir -p "$WORKDIR/values" "$WORKDIR/platform" "$WORKDIR/renders"

# ── Fixture writers ───────────────────────────────────────────────────────

# write_platform_values <file> <project> <kafka> <flagger>
write_platform_values() {
	local file="$1" project="$2" kafka="$3" flagger="$4"
	cat >"$file" <<EOF
[values]
project_name = "$project"
project_author = "CI Bot <ci@github.com>"
template_repo_url = "https://example.com/example/service-template.git"
template_ref = "main"
feature_redis = true
feature_s3 = true
feature_gravitino = false
feature_postgres = true
feature_kafka = $kafka
feature_flagger = $flagger
feature_keda = false
feature_gha_runner = false
event_source_kafka = $kafka
enable_image_updates = false
target_namespace = "default"
manage_namespace = true
github_org = "$GITHUB_ORG"
github_repo = "rust-knative-flux-template"
default_branch = "main"
image_registry = "$IMAGE_REGISTRY"
git_auth_secret = ""
image_pull_secret = ""
custom_domain = ""
network_policy_allow_all = false
use_default_scaling = false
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
staging_min_scale = "1"
staging_max_scale = "5"
staging_cpu_request = "200m"
staging_cpu_limit = "800m"
staging_memory_request = "128Mi"
staging_memory_limit = "384Mi"
prod_min_scale = "2"
prod_max_scale = "20"
prod_cpu_request = "250m"
prod_cpu_limit = "1000m"
prod_memory_request = "256Mi"
prod_memory_limit = "512Mi"
postgres_version = "18"
postgres_pooler = true
postgres_pooler_instances_dev = "1"
postgres_pooler_instances_staging = "2"
postgres_pooler_instances_prod = "4"
postgres_instances_dev = "1"
postgres_instances_staging = "2"
postgres_instances_prod = "3"
postgres_storage_class = "standard"
backup_schedule = "0 2 * * *"
backup_retention_dev = "7"
backup_retention_staging = "14"
backup_retention_prod = "30"
barman_plugin_installed = false
ceph_rgw_endpoint_dev = "http://rook-ceph-rgw-ceph-objectstore.rook-ceph.svc:80"
ceph_rgw_endpoint_staging = "https://rook-ceph-rgw-ceph-objectstore.rook-ceph.svc:443"
ceph_rgw_endpoint_prod = "https://rook-ceph-rgw-ceph-objectstore.rook-ceph.svc:443"
ceph_bucket_storage_class = "ceph-bucket"
kafka_broker_url = "$KAFKA_DEV"
kafka_topic = "events"
kafka_source_topic = ""
kafka_publish_topic = ""
kafka_event_name = "com.example.service.event.published"
canary_success_rate_threshold = "99"
canary_latency_threshold_ms = "500"
flagger_prometheus_url_staging = "$PROM_STAGING"
flagger_prometheus_url_prod = "$PROM_PROD"
flagger_operator_metrics_server = "$PROM_DEV"
flagger_load_tester_namespace = "flagger-system"
flagger_load_tester_service_name = "k6-loadtester"
flagger_load_tester_scheme = "http"
flagger_load_tester_port = "80"
flagger_load_tester_path = "/launch-test"
flagger_load_test_smoke_path = "/health/live"
flagger_load_test_path = "/health/live"
flagger_load_test_smoke_timeout = "1m"
flagger_load_test_timeout = "5m"
EOF
}

# write_service_values <file> (reads V_* globals set by v()/run_variant)
write_service_values() {
	local file="$1"
	cat >"$file" <<EOF
[values]
service_slug = "$V_SVC_SLUG"
generation_profile = "default"
db_name = "$V_DB"
project_slug = "$V_PROJECT"
image_registry = "$IMAGE_REGISTRY"
github_org = "$GITHUB_ORG"
include_redis = $V_REDIS_BOOL
include_postgres = $V_PG_BOOL
include_s3 = $V_S3_BOOL
kafka_publish = $V_PUB_BOOL
kafka_source = $V_SRC_BOOL
workload_deployment = $V_DEPLOY_BOOL
workload_strategy_type = "$V_STRATEGY"
workload_pdb_enabled = $V_PDB_BOOL
enable_flagger = $V_FLAGGER_BOOL
enable_image_updates = $V_IMG_BOOL
enable_service_account = $V_SA_BOOL
service_account_cluster_wide = $V_SA_CLUSTER_BOOL
service_account_api_group = "$V_SA_API_GROUP"
service_account_resources = "$V_SA_RESOURCES"
service_account_verbs = "$V_SA_VERBS"
replicas = "$V_REPLICAS"
pdb_enabled = $V_PDB_BOOL
service_account = "$V_SERVICE_ACCOUNT"
target_namespace_dev = "$V_PROJECT-dev"
target_namespace_staging = "$V_PROJECT-staging"
target_namespace_prod = "$V_PROJECT-prod"
pg_cluster = "$V_PROJECT-postgres"
pg_app_secret = "$V_PROJECT-postgres-app"
pg_ca_secret = "$V_PROJECT-postgres-ca"
pg_pooler_host = "$V_PROJECT-postgres-rw-pooler"
redis_url = "redis://redis.$V_PROJECT-dev.svc.cluster.local:6379"
otel_endpoint = "http://otel-collector.observability.svc.cluster.local:4317"
kafka_bootstrap_servers = "$KAFKA_DEV"
kafka_bootstrap_servers_staging = "$KAFKA_STAGING"
kafka_bootstrap_servers_prod = "$KAFKA_PROD"
kafka_topic = "$SVC_NAME-events"
kafka_consumer_group = "$SVC_NAME-consumers"
kafka_source_topic = "$V_SOURCE_TOPIC"
kafka_publish_topic = "$V_PUBLISH_TOPIC"
canary_success_rate_threshold = "99"
canary_latency_threshold_ms = "500"
EOF
}

bool() { if [[ "$1" == "1" ]]; then printf 'true'; else printf 'false'; fi; }

# append_workspace_member <Cargo.toml> <member>
append_workspace_member() {
	python3 - "$1" "$2" <<'PY'
import re
import sys

path, member = sys.argv[1], sys.argv[2]
text = open(path, encoding="utf-8").read()
match = re.search(r"(members\s*=\s*\[)([^\]]*)(\])", text, re.S)
if not match:
    sys.exit(f"no [workspace] members array in {path}")
inner = match.group(2)
existing = re.findall(r'"([^"]+)"', inner)
if member in existing:
    sys.exit(0)
if inner.strip():
    new_inner = inner.rstrip()
    if not new_inner.endswith(","):
        new_inner += ","
    new_inner += f'\n    "{member}",\n'
else:
    new_inner = f'\n    "{member}",\n'
text = text[:match.start(2)] + new_inner + text[match.end(2):]
open(path, "w", encoding="utf-8").write(text)
PY
}

# ── Generation ────────────────────────────────────────────────────────────

# prepare_platform_template <source-dir>
#
# The platform template root also contains this test harness. Rendering the
# platform straight from the worktree would make cargo-generate parse (and
# reject) the harness' own guard strings, and would copy a test-only script into
# the generated fixture. Snapshot the template into /tmp and drop only the
# harness; the service-template itself is still rendered from TEMPLATE_PATH.
prepare_platform_template() {
	local source="$1"
	local dest="$WORKDIR/platform-template"
	rm -rf "$dest"
	mkdir -p "$dest"
	if command -v git >/dev/null 2>&1 && git -C "$source" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
		git -C "$source" archive HEAD | tar -x -C "$dest"
	else
		tar -C "$source" \
			--exclude='./.git' \
			--exclude='./target' \
			--exclude='./scripts/test-service-renders.sh' \
			-cf - . | tar -x -C "$dest"
	fi
	rm -f "$dest/scripts/test-service-renders.sh"
	printf '%s\n' "$dest"
}

gen_platform() {
	local name="$1" values="$2" dest="$3"
	local log="$WORKDIR/generate-platform-$name.log"
	rm -rf "$dest"
	mkdir -p "$dest"
	if ! cargo generate --path "$PLATFORM_TEMPLATE" --name "$name" --init \
		--values-file "$values" --destination "$dest" --silent \
		>"$log" 2>&1; then
		tail -40 "$log" >&2
		die "platform generation failed for $name"
	fi
}

gen_service() {
	local platform="$1" dir_name="$2" svc_slug="$3" values="$4"
	local dest="$platform/services/$dir_name"
	local log="$WORKDIR/generate-service-$dir_name.log"
	rm -rf "$dest"
	mkdir -p "$dest"
	if ! cargo generate --path "$TEMPLATE_PATH" --name "$svc_slug" --init \
		--values-file "$values" --destination "$dest" --silent \
		>"$log" 2>&1; then
		tail -40 "$log" >&2
		die "service generation failed for $dir_name"
	fi
	append_workspace_member "$platform/Cargo.toml" "services/$dir_name"
}

# ── Rendering ─────────────────────────────────────────────────────────────

render_variant() {
	local platform="$1" svc_dir="$2" render_dir="$3"
	local env ns
	for env in dev staging prod; do
		mkdir -p "$render_dir/$env"
		if ! kubectl kustomize "$platform/services/$svc_dir/deploy/overlays/$env" \
			>"$render_dir/$env/overlay.yaml" 2>"$render_dir/$env/kustomize.err"; then
			fail "$V_NAME/$env kustomize render"
			return 1
		fi
		ns="$(yq -r 'select(.kind == "HelmRelease") | .metadata.namespace' "$render_dir/$env/overlay.yaml")"
		if [[ -z "$ns" || "$ns" == "null" ]]; then
			fail "$V_NAME/$env overlay namespace"
			return 1
		fi
		yq 'select(.kind == "HelmRelease") | .spec.values' "$render_dir/$env/overlay.yaml" >"$render_dir/$env/values.yaml"
		if ! helm template "$SVC_NAME" "$CHART_DIR" -f "$render_dir/$env/values.yaml" \
			--namespace "$ns" --kube-version 1.32.0 \
			>"$render_dir/$env/chart.yaml" 2>"$render_dir/$env/helm.err"; then
			fail "$V_NAME/$env helm render"
			return 1
		fi
		# Apply the HelmRelease postRenderers with kustomize, mirroring Flux.
		if [[ "$(yq -r 'select(.kind == "HelmRelease") | .spec.postRenderers | length' "$render_dir/$env/overlay.yaml" | head -1)" != "0" ]]; then
			mkdir -p "$render_dir/$env/postrender"
			cp "$render_dir/$env/chart.yaml" "$render_dir/$env/postrender/resources.yaml"
			python3 - "$render_dir/$env/overlay.yaml" "$render_dir/$env/postrender/kustomization.yaml" <<'PYPOST'
import sys, yaml
with open(sys.argv[1], encoding="utf-8") as handle:
    docs = [doc for doc in yaml.safe_load_all(handle) if isinstance(doc, dict)]
release = next(doc for doc in docs if doc.get("kind") == "HelmRelease")
patches = [
    patch
    for renderer in ((release.get("spec") or {}).get("postRenderers") or [])
    for patch in ((renderer.get("kustomize") or {}).get("patches") or [])
]
with open(sys.argv[2], "w", encoding="utf-8") as handle:
    yaml.safe_dump({"resources": ["resources.yaml"], "patches": patches}, handle)
PYPOST
			if ! kubectl kustomize "$render_dir/$env/postrender" \
				>"$render_dir/$env/postrendered.yaml" 2>"$render_dir/$env/postrender.err"; then
				fail "$V_NAME/$env postRenderer kustomize"
				return 1
			fi
		else
			cp "$render_dir/$env/chart.yaml" "$render_dir/$env/postrendered.yaml"
		fi
	done
	if [[ -d "$platform/services/$svc_dir/deploy/flux" ]]; then
		if ! kubectl kustomize "$platform/services/$svc_dir/deploy/flux" \
			>"$render_dir/flux.yaml" 2>"$render_dir/flux.err"; then
			fail "$V_NAME flux kustomize render"
			return 1
		fi
	fi
	return 0
}

# ── Verifier ──────────────────────────────────────────────────────────────

write_verifier() {
	cat >"$WORKDIR/verify.py" <<'PY'
#!/usr/bin/env python3
"""Structural assertions for one service render variant (Task 22)."""

import argparse
import copy
import os
import shutil
import subprocess
import sys

import yaml

LIQUID_OPEN = "{" + "{"
LIQUID_TAG = "{" + "%"

ENVS = ("dev", "staging", "prod")
# service-template overlay defaults (deploy/overlays/*/kustomization.yaml).
SCALE = {"dev": (0, 3), "staging": (1, 5), "prod": (2, 20)}
REPLICAS = {"dev": 1, "staging": 2, "prod": 3}


def load_docs(path):
    with open(path, encoding="utf-8") as handle:
        return [doc for doc in yaml.safe_load_all(handle) if isinstance(doc, dict) and doc]


def kind_of(doc):
    return doc.get("kind")


def name_of(doc):
    return (doc.get("metadata") or {}).get("name")


def api_of(doc):
    return doc.get("apiVersion", "")


def env_map(container):
    result = {}
    for entry in container.get("env") or []:
        if isinstance(entry, dict) and "name" in entry:
            result[entry["name"]] = entry
    return result


def secret_ref(entry):
    return ((entry or {}).get("valueFrom") or {}).get("secretKeyRef") or {}


def configmap_ref(entry):
    return ((entry or {}).get("valueFrom") or {}).get("configMapKeyRef") or {}


def nonzero(value):
    if value is None:
        return False
    if isinstance(value, str):
        return value.strip() not in ("", "0", "0%")
    return value != 0


def set_json_pointer(doc, path, value, op="replace"):
    parts = [part.replace("~1", "/").replace("~0", "~") for part in path.split("/")[1:]]
    current = doc
    for part in parts[:-1]:
        if isinstance(current, list):
            current = current[int(part)]
        else:
            current = current[part]
    last = parts[-1]
    if isinstance(current, list):
        if op == "add" and last == "-":
            current.append(value)
            return
        index = int(last)
        if op == "add":
            current.insert(index, value)
        elif op == "remove":
            current.pop(index)
        else:
            current[index] = value
    else:
        if op == "remove":
            current.pop(last, None)
        else:
            current[last] = value


def apply_post_renderers(chart, release):
    rendered = copy.deepcopy(chart)
    post_renderers = release.get("spec", {}).get("postRenderers") or []
    for renderer in post_renderers:
        patches = ((renderer.get("kustomize") or {}).get("patches") or [])
        for patch_def in patches:
            target = patch_def.get("target") or {}
            body = patch_def.get("patch")
            if not isinstance(body, str):
                continue
            operations = yaml.safe_load(body) or []
            for doc in rendered:
                if target.get("kind") and kind_of(doc) != target.get("kind"):
                    continue
                if target.get("name") and name_of(doc) != target.get("name"):
                    continue
                for operation in operations:
                    set_json_pointer(
                        doc,
                        operation["path"],
                        operation.get("value"),
                        operation.get("op", "replace"),
                    )
    return rendered


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--kind", choices=("knative", "deployment"), required=True)
    parser.add_argument("--svc", required=True)
    parser.add_argument("--svc-slug", required=True)
    parser.add_argument("--svc-dir", required=True)
    parser.add_argument("--render-dir", required=True)
    parser.add_argument("--base-hr", required=True)
    parser.add_argument("--project", required=True)
    parser.add_argument("--registry", required=True)
    parser.add_argument("--org", required=True)
    parser.add_argument("--db-name", required=True)
    parser.add_argument("--redis", type=int, default=1)
    parser.add_argument("--postgres", type=int, default=0)
    parser.add_argument("--s3", type=int, default=0)
    parser.add_argument("--kafka-publish", type=int, default=0)
    parser.add_argument("--kafka-source", type=int, default=0)
    parser.add_argument("--flagger", type=int, default=0)
    parser.add_argument("--image-updates", type=int, default=0)
    parser.add_argument("--pdb", choices=("on", "off"), default="on")
    parser.add_argument("--strategy", choices=("RollingUpdate", "Recreate"), default="RollingUpdate")
    parser.add_argument("--replicas", default="")
    parser.add_argument("--source-topic", default="")
    parser.add_argument("--publish-topic", default="")
    parser.add_argument("--service-account", default="")
    parser.add_argument("--ns-dev", required=True)
    parser.add_argument("--ns-staging", required=True)
    parser.add_argument("--ns-prod", required=True)
    parser.add_argument("--kafka-dev", required=True)
    parser.add_argument("--kafka-staging", required=True)
    parser.add_argument("--kafka-prod", required=True)
    parser.add_argument("--enable-service-account", type=int, default=0)
    parser.add_argument("--service-account-cluster-wide", type=int, default=0)
    parser.add_argument("--service-account-api-group", default="")
    parser.add_argument("--service-account-resources", default="configmaps")
    parser.add_argument("--service-account-verbs", default="get,list,watch")
    args = parser.parse_args()

    effective_source = bool(args.kafka_source) and args.kind == "knative"
    effective_flagger = bool(args.flagger) and args.kind == "knative"
    source_topic = args.source_topic or f"{args.svc}-events"
    publish_topic = args.publish_topic or f"{args.svc}-events"
    source_key = source_topic.lower().replace(".", "-").replace("_", "-")
    dlq_name = f"{args.svc}-{source_key}-dlq"[:63]
    if dlq_name.endswith("-"):
        dlq_name = dlq_name[:-1]

    namespaces = {"dev": args.ns_dev, "staging": args.ns_staging, "prod": args.ns_prod}
    kafka = {"dev": args.kafka_dev, "staging": args.kafka_staging, "prod": args.kafka_prod}
    failures = 0

    def check(label, condition, detail=""):
        nonlocal failures
        if condition:
            print(f"PASS {label}")
        else:
            print(f"FAIL {label}" + (f": {detail}" if detail else ""))
            failures += 1

    base_text = open(args.base_hr, encoding="utf-8").read()

    for env in ENVS:
        prefix = f"{args.name}/{env}"
        overlay_path = os.path.join(args.render_dir, env, "overlay.yaml")
        chart_path = os.path.join(args.render_dir, env, "chart.yaml")
        postrendered_path = os.path.join(args.render_dir, env, "postrendered.yaml")
        try:
            overlay = load_docs(overlay_path)
            check(f"{prefix} overlay YAML parses", True)
        except Exception as exc:  # noqa: BLE001 - report the parse failure
            check(f"{prefix} overlay YAML parses", False, repr(exc))
            continue
        try:
            chart = load_docs(chart_path)
            check(f"{prefix} chart YAML parses", True)
        except Exception as exc:  # noqa: BLE001
            check(f"{prefix} chart YAML parses", False, repr(exc))
            continue
        try:
            postrendered = load_docs(postrendered_path)
            check(f"{prefix} postrendered YAML parses", True)
        except Exception as exc:  # noqa: BLE001
            check(f"{prefix} postrendered YAML parses", False, repr(exc))
            continue

        chart_text = open(chart_path, encoding="utf-8").read()

        releases = [doc for doc in overlay if kind_of(doc) == "HelmRelease"]
        check(f"{prefix} HelmRelease present", len(releases) == 1, f"count={len(releases)}")
        if not releases:
            continue
        release = releases[0]
        patched_chart = None
        post_patches = [
            patch
            for renderer in (release.get("spec", {}).get("postRenderers") or [])
            for patch in ((renderer.get("kustomize") or {}).get("patches") or [])
        ]
        post_dir = os.path.join(args.render_dir, env, "post")
        os.makedirs(post_dir, exist_ok=True)
        shutil.copyfile(chart_path, os.path.join(post_dir, "manifest.yaml"))
        with open(os.path.join(post_dir, "kustomization.yaml"), "w", encoding="utf-8") as handle:
            yaml.safe_dump(
                {
                    "apiVersion": "kustomize.config.k8s.io/v1beta1",
                    "kind": "Kustomization",
                    "resources": ["manifest.yaml"],
                    "patches": post_patches,
                },
                handle,
            )
        try:
            applied = subprocess.run(
                ["kubectl", "kustomize", post_dir],
                check=True,
                capture_output=True,
                text=True,
            ).stdout
            patched_chart = [doc for doc in yaml.safe_load_all(applied) if isinstance(doc, dict) and doc]
            check(f"{prefix} postRenderers apply via kustomize", True)
        except Exception as exc:  # noqa: BLE001 - report the render failure
            check(f"{prefix} postRenderers apply via kustomize", False, repr(exc))
        raw_chart = chart
        chart = apply_post_renderers(raw_chart, release)
        values = release.get("spec", {}).get("values", {}) or {}
        app = (values.get("services") or {}).get("app") or {}
        env_entries = app.get("env") or []
        envs = env_map({"env": env_entries})

        check(f"{prefix} HelmRelease name", name_of(release) == args.svc, name_of(release))
        check(
            f"{prefix} HelmRelease namespace",
            (release.get("metadata") or {}).get("namespace") == namespaces[env],
            (release.get("metadata") or {}).get("namespace"),
        )
        check(f"{prefix} env names unique", len(env_entries) == len(envs), f"{len(env_entries)} vs {len(envs)}")
        check(f"{prefix} no objectBuckets value", "objectBuckets" not in values)
        check(f"{prefix} base HelmRelease has no objectBuckets", "objectBuckets" not in base_text)
        check(
            f"{prefix} base HelmRelease has no removed flagger prometheusAddress",
            "prometheusAddress" not in base_text,
        )

        workload = None
        kafka_sources = [doc for doc in chart if kind_of(doc) == "KafkaSource"]
        canaries = [doc for doc in chart if kind_of(doc) == "Canary"]
        if args.kind == "knative":
            services = [
                doc
                for doc in chart
                if kind_of(doc) == "Service" and api_of(doc).startswith("serving.knative.dev/")
            ]
            app_services = [doc for doc in services if name_of(doc) == args.svc]
            expected_services = 2 if effective_source else 1
            check(
                f"{prefix} Knative Service count",
                len(services) == expected_services,
                f"expected={expected_services} count={len(services)}",
            )
            check(f"{prefix} Knative Service present", len(app_services) == 1, f"count={len(app_services)}")
            check(f"{prefix} no Deployment", not any(kind_of(doc) == "Deployment" for doc in chart))
            check(f"{prefix} no core v1 Service", not any(kind_of(doc) == "Service" and api_of(doc) == "v1" for doc in chart))
            check(f"{prefix} no HorizontalPodAutoscaler", not any(kind_of(doc) == "HorizontalPodAutoscaler" for doc in chart))

            expected_sources = 1 if effective_source else 0
            check(
                f"{prefix} KafkaSource count",
                len(kafka_sources) == expected_sources,
                f"expected={expected_sources} count={len(kafka_sources)}",
            )
            expected_canaries = 1 if effective_flagger else 0
            check(
                f"{prefix} Canary count",
                len(canaries) == expected_canaries,
                f"expected={expected_canaries} count={len(canaries)}",
            )

            if app_services:
                workload = app_services[0]
                check(f"{prefix} Knative Service name", name_of(workload) == args.svc, name_of(workload))
                annotations = (
                    ((workload.get("spec") or {}).get("template") or {}).get("metadata") or {}
                ).get("annotations") or {}
                expected_min, expected_max = SCALE[env]
                check(
                    f"{prefix} scaling min-scale",
                    annotations.get("autoscaling.knative.dev/min-scale") == str(expected_min),
                    annotations.get("autoscaling.knative.dev/min-scale"),
                )
                check(
                    f"{prefix} scaling max-scale",
                    annotations.get("autoscaling.knative.dev/max-scale") == str(expected_max),
                    annotations.get("autoscaling.knative.dev/max-scale"),
                )
                pod_spec = ((workload.get("spec") or {}).get("template") or {}).get("spec") or {}
                check(f"{prefix} containerConcurrency", pod_spec.get("containerConcurrency") == 100, pod_spec.get("containerConcurrency"))
                check(f"{prefix} timeoutSeconds", pod_spec.get("timeoutSeconds") == 300, pod_spec.get("timeoutSeconds"))

            if effective_flagger:
                check(f"{prefix} canary targets Knative Service", bool(canaries) and name_of(canaries[0]) == args.svc)
                flagger = app.get("flagger") or {}
                metrics = flagger.get("metrics") or {}
                check(
                    f"{prefix} flagger successRateThreshold",
                    metrics.get("successRateThreshold") == 99,
                    metrics.get("successRateThreshold"),
                )
                check(
                    f"{prefix} flagger latencyP99ThresholdMs",
                    metrics.get("latencyP99ThresholdMs") == 500,
                    metrics.get("latencyP99ThresholdMs"),
                )
                check(
                    f"{prefix} flagger removed prometheusAddress",
                    "prometheusAddress" not in metrics,
                    metrics,
                )
                check(
                    f"{prefix} flagger loadTest disabled",
                    (flagger.get("loadTest") or {}).get("enabled") is False,
                    flagger.get("loadTest"),
                )
                if canaries:
                    analysis = (canaries[0].get("spec") or {}).get("analysis") or {}
                    metric_names = [
                        metric.get("name")
                        for metric in (analysis.get("metrics") or [])
                        if isinstance(metric, dict)
                    ]
                    check(
                        f"{prefix} canary builtin metric gates",
                        metric_names == ["request-success-rate", "request-duration"],
                        metric_names,
                    )
                    check(
                        f"{prefix} canary k6 webhooks disabled",
                        not (analysis.get("webhooks") or []),
                        analysis.get("webhooks"),
                    )
        else:
            deployments = [doc for doc in chart if kind_of(doc) == "Deployment" and api_of(doc) == "apps/v1"]
            check(f"{prefix} Deployment present", len(deployments) == 1, f"count={len(deployments)}")
            check(
                f"{prefix} no Knative Service",
                not any(api_of(doc).startswith("serving.knative.dev/") for doc in chart),
            )
            check(f"{prefix} no autoscaling.knative.dev", "autoscaling.knative.dev" not in chart_text)
            check(f"{prefix} no HorizontalPodAutoscaler", not any(kind_of(doc) == "HorizontalPodAutoscaler" for doc in chart))
            check(f"{prefix} no Canary", not any(kind_of(doc) == "Canary" for doc in chart))
            check(f"{prefix} no KafkaSource", not any(kind_of(doc) == "KafkaSource" for doc in chart))

            core_services = [doc for doc in chart if kind_of(doc) == "Service" and api_of(doc) == "v1"]
            check(f"{prefix} core Service present", len(core_services) == 1, f"count={len(core_services)}")
            if core_services:
                check(f"{prefix} core Service name", name_of(core_services[0]) == args.svc, name_of(core_services[0]))
                ports = ((core_services[0].get("spec") or {}).get("ports") or [{}])[0]
                check(f"{prefix} core Service port 80", ports.get("port") == 80, ports.get("port"))
                check(f"{prefix} core Service targetPort 8080", ports.get("targetPort") == 8080, ports.get("targetPort"))

            pdbs = [doc for doc in chart if kind_of(doc) == "PodDisruptionBudget"]
            pdb_expected = args.pdb == "on" and args.replicas != "1" and env != "dev"
            if pdb_expected:
                check(f"{prefix} PodDisruptionBudget present", len(pdbs) == 1, f"count={len(pdbs)}")
                if pdbs:
                    spec = pdbs[0].get("spec") or {}
                    active = [key for key in ("minAvailable", "maxUnavailable") if nonzero(spec.get(key))]
                    check(
                        f"{prefix} PDB exactly one non-zero field",
                        len(active) == 1,
                        f"active={active} spec={spec}",
                    )
            else:
                check(f"{prefix} no PodDisruptionBudget", len(pdbs) == 0, f"count={len(pdbs)}")

            strategy_patch = None
            for renderer in release.get("spec", {}).get("postRenderers") or []:
                for patch in (renderer.get("kustomize") or {}).get("patches") or []:
                    target = patch.get("target") or {}
                    body = patch.get("patch")
                    if target.get("kind") == "Deployment" and isinstance(body, str) and "/spec/strategy" in body:
                        strategy_patch = patch
            strategy_values = ((app.get("workload") or {}).get("strategy") or {})
            check(
                f"{prefix} values strategy type",
                strategy_values.get("type") == args.strategy,
                strategy_values,
            )
            if args.strategy == "Recreate":
                check(
                    f"{prefix} Recreate values omit rolling fields",
                    "maxUnavailable" not in strategy_values
                    and "maxSurge" not in strategy_values,
                    strategy_values,
                )
            check(
                f"{prefix} no Deployment strategy postRenderer",
                strategy_patch is None,
                strategy_patch,
            )

            if deployments:
                workload = deployments[0]
                check(f"{prefix} Deployment name", name_of(workload) == args.svc, name_of(workload))
                expected_replicas = int(args.replicas) if args.replicas else REPLICAS[env]
                check(f"{prefix} replicas", (workload.get("spec") or {}).get("replicas") == expected_replicas, (workload.get("spec") or {}).get("replicas"))
                annotations = (
                    ((workload.get("spec") or {}).get("template") or {}).get("metadata") or {}
                ).get("annotations") or {}
                check(
                    f"{prefix} no Knative annotations",
                    not any(key.startswith("autoscaling.knative.dev") for key in annotations),
                    annotations,
                )

            applied_deployments = [
                doc
                for doc in (patched_chart or [])
                if kind_of(doc) == "Deployment" and api_of(doc) == "apps/v1"
            ]
            if args.strategy == "Recreate":
                check(f"{prefix} applied Recreate Deployment present", len(applied_deployments) == 1, f"count={len(applied_deployments)}")
                if applied_deployments:
                    strategy = (applied_deployments[0].get("spec") or {}).get("strategy") or {}
                    check(f"{prefix} applied Recreate strategy", strategy.get("type") == "Recreate", strategy)
                    check(f"{prefix} applied Recreate drops rollingUpdate", "rollingUpdate" not in strategy, strategy)
            elif patched_chart is not None:
                applied_deployments = [
                    doc for doc in patched_chart if kind_of(doc) == "Deployment" and api_of(doc) == "apps/v1"
                ]
                check(f"{prefix} applied RollingUpdate Deployment present", len(applied_deployments) == 1, f"count={len(applied_deployments)}")
                if applied_deployments:
                    strategy = (applied_deployments[0].get("spec") or {}).get("strategy") or {}
                    check(f"{prefix} applied RollingUpdate strategy", strategy.get("type") == "RollingUpdate", strategy)

        pod_spec = {}
        container = {}
        if workload is not None:
            pod_spec = ((workload.get("spec") or {}).get("template") or {}).get("spec") or {}
            containers = pod_spec.get("containers") or []
            container = containers[0] if containers else {}

        # ── PostgreSQL reuse ──────────────────────────────────────────────
        databases = [doc for doc in overlay if kind_of(doc) == "Database"]
        if args.postgres:
            check(f"{prefix} Database CR present", len(databases) == 1, f"count={len(databases)}")
            if databases:
                database = databases[0]
                check(f"{prefix} Database apiVersion", api_of(database) == "postgresql.cnpg.io/v1", api_of(database))
                check(f"{prefix} Database name", name_of(database) == args.svc, name_of(database))
                spec = database.get("spec") or {}
                check(f"{prefix} Database spec.name", spec.get("name") == args.db_name, spec.get("name"))
                check(
                    f"{prefix} Database cluster name",
                    ((spec.get("cluster") or {}).get("name")) == f"{args.project}-postgres",
                    (spec.get("cluster") or {}).get("name"),
                )
                check(f"{prefix} Database owner", spec.get("owner") == "app", spec.get("owner"))
                check(f"{prefix} Database ensure", spec.get("ensure") == "present", spec.get("ensure"))
            forbidden = {
                "Cluster",
                "Pooler",
                "ScheduledBackup",
                "ObjectStore",
            }
            check(
                f"{prefix} no CNPG Cluster/Pooler/backup CR",
                not any(kind_of(doc) in forbidden for doc in overlay),
            )

            container_env = env_map(container)
            database_env = container_env.get("APP__POSTGRES__DATABASE") or {}
            check(f"{prefix} PG database env", database_env.get("value") == args.db_name, database_env.get("value"))
            url_env = container_env.get("APP__POSTGRES__URL") or {}
            url_ref = secret_ref(url_env)
            check(
                f"{prefix} PG URL secret ref",
                url_ref.get("name") == f"{args.project}-postgres-app" and url_ref.get("key") == "uri",
                url_ref,
            )
            host_env = container_env.get("APP__POSTGRES__HOST") or {}
            pooler = f"{args.project}-postgres-rw-pooler"
            if pooler:
                check(f"{prefix} PG host pooler env", host_env.get("value") == pooler, host_env.get("value"))
            else:
                check(f"{prefix} PG host omitted", "APP__POSTGRES__HOST" not in container_env)

            mounts = {
                (mount.get("name")): mount
                for mount in (container.get("volumeMounts") or [])
                if isinstance(mount, dict)
            }
            ca_mount = mounts.get("postgres-ca") or {}
            check(f"{prefix} PG CA mount path", ca_mount.get("mountPath") == "/etc/secrets/pg-ca", ca_mount)
            check(f"{prefix} PG CA mount readOnly", ca_mount.get("readOnly") is True, ca_mount)
            volumes = {
                (volume.get("name")): volume
                for volume in (pod_spec.get("volumes") or [])
                if isinstance(volume, dict)
            }
            ca_volume = volumes.get("postgres-ca") or {}
            secret = ca_volume.get("secret") or {}
            check(f"{prefix} PG CA secret name", secret.get("secretName") == f"{args.project}-postgres-ca", secret)
            items = secret.get("items") or []
            check(
                f"{prefix} PG CA secret item",
                any(item.get("key") == "ca.crt" and item.get("path") == "ca.crt" for item in items if isinstance(item, dict)),
                items,
            )
        else:
            check(f"{prefix} no Database CR", len(databases) == 0, f"count={len(databases)}")
            container_env = env_map(container)
            check(
                f"{prefix} no PG env",
                not any(key.startswith("APP__POSTGRES__") for key in container_env),
                sorted(container_env),
            )
            check(
                f"{prefix} no PG CA mount",
                not any((mount.get("name") == "postgres-ca") for mount in (container.get("volumeMounts") or []) if isinstance(mount, dict)),
            )

        # ── S3 reuse ──────────────────────────────────────────────────────
        container_env = env_map(container)
        if args.s3:
            access = secret_ref(container_env.get("AWS_ACCESS_KEY_ID") or {})
            secret_key = secret_ref(container_env.get("AWS_SECRET_ACCESS_KEY") or {})
            bucket_host = configmap_ref(container_env.get("BUCKET_HOST") or {})
            bucket_port = configmap_ref(container_env.get("BUCKET_PORT") or {})
            bucket_name = configmap_ref(container_env.get("APP__S3__BUCKET") or {})
            check(
                f"{prefix} S3 access key ref",
                access.get("name") == f"{args.project}-app-data" and access.get("key") == "AWS_ACCESS_KEY_ID",
                access,
            )
            check(
                f"{prefix} S3 secret key ref",
                secret_key.get("name") == f"{args.project}-app-data" and secret_key.get("key") == "AWS_SECRET_ACCESS_KEY",
                secret_key,
            )
            check(
                f"{prefix} S3 bucket host ref",
                bucket_host.get("name") == f"{args.project}-app-data" and bucket_host.get("key") == "BUCKET_HOST",
                bucket_host,
            )
            check(
                f"{prefix} S3 bucket port ref",
                bucket_port.get("name") == f"{args.project}-app-data" and bucket_port.get("key") == "BUCKET_PORT",
                bucket_port,
            )
            endpoint_env = container_env.get("APP__S3__ENDPOINT") or {}
            check(
                f"{prefix} S3 endpoint",
                endpoint_env.get("value") == "http://$(BUCKET_HOST):$(BUCKET_PORT)",
                endpoint_env.get("value"),
            )
            check(
                f"{prefix} S3 bucket name ref",
                bucket_name.get("name") == f"{args.project}-app-data" and bucket_name.get("key") == "BUCKET_NAME",
                bucket_name,
            )
        else:
            check(
                f"{prefix} no S3 env",
                not any(key.startswith("APP__S3__") or key in ("AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "BUCKET_HOST", "BUCKET_PORT") for key in container_env),
                sorted(container_env),
            )

        # ── Kafka publish/source ──────────────────────────────────────────
        broker_env = container_env.get("APP__KAFKA__BROKER_URL") or {}
        if args.kafka_publish or args.kafka_source:
            check(f"{prefix} Kafka broker env", broker_env.get("value") == kafka[env], broker_env.get("value"))
        else:
            check(f"{prefix} no Kafka broker env", "APP__KAFKA__BROKER_URL" not in container_env)

        for _env_name, _config_name in (
            ("default", "default.toml"),
            ("development", "development.toml"),
            ("production", "production.toml"),
        ):
            _config_path = os.path.join(args.svc_dir, "config", _config_name)
            _config_text = open(_config_path, encoding="utf-8").read() if os.path.exists(_config_path) else ""
            if args.kafka_publish:
                check(
                    f"{prefix} {_env_name} publisher topic",
                    f'topic = "{publish_topic}"' in _config_text,
                    _config_text,
                )
                if effective_source and publish_topic != source_topic:
                    check(
                        f"{prefix} {_env_name} publisher topic differs from source",
                        f'topic = "{source_topic}"' not in _config_text,
                        _config_text,
                    )
            else:
                check(
                    f"{prefix} {_env_name} no publisher config",
                    "[kafka]" not in _config_text,
                    _config_text,
                )

        sources = ((values.get("kafka") or {}).get("sources") or {})
        post_renderers = release.get("spec", {}).get("postRenderers") or []
        dlq_target = dlq_name
        if effective_source:
            check(f"{prefix} kafka.sources values", bool(sources))
            check(f"{prefix} kafka.sources key", source_key in sources, sorted(sources))
            check(f"{prefix} kafka.sources excludes publish topic", set(sources) == {source_key}, sorted(sources))
            if source_key in sources:
                check(
                    f"{prefix} kafka.sources topic",
                    (sources[source_key] or {}).get("topic") == source_topic,
                    (sources[source_key] or {}).get("topic"),
                )
                if args.kafka_publish and publish_topic != source_topic:
                    check(
                        f"{prefix} kafka.sources does not consume publish topic",
                        (sources[source_key] or {}).get("topic") != publish_topic,
                        (sources[source_key] or {}).get("topic"),
                    )
            patch_target = None
            patch_body = None
            if post_renderers:
                patches = ((post_renderers[0].get("kustomize") or {}).get("patches") or [])
                if patches:
                    patch_target = (patches[0].get("target") or {}).get("name")
                    patch_body = patches[0].get("patch")
            check(f"{prefix} DLQ postRenderer target", patch_target == dlq_target, patch_target)
            check(
                f"{prefix} DLQ postRenderer strips env",
                isinstance(patch_body, str)
                and "/spec/template/spec/containers/0/env" in patch_body
                and "value: []" in patch_body,
                patch_body,
            )
            if kafka_sources:
                source = kafka_sources[0]
                source_topics = (source.get("spec") or {}).get("topics") or []
                check(
                    f"{prefix} KafkaSource consumes source topic",
                    source_topics == [source_topic],
                    source_topics,
                )
                if args.kafka_publish and publish_topic != source_topic:
                    check(
                        f"{prefix} KafkaSource does not consume publish topic",
                        all(publish_topic not in (doc.get("spec", {}).get("topics") or []) for doc in kafka_sources),
                        [doc.get("spec", {}).get("topics") for doc in kafka_sources],
                    )
                sink_ref = (((source.get("spec") or {}).get("sink") or {}).get("ref") or {})
                check(f"{prefix} KafkaSource sink", sink_ref.get("name") == args.svc, sink_ref)
                dead_letter = ((((source.get("spec") or {}).get("delivery") or {}).get("deadLetterSink") or {}).get("ref") or {})
                check(f"{prefix} KafkaSource DLQ ref", dead_letter.get("name") == dlq_target, dead_letter)
            dlq_services = [
                doc
                for doc in raw_chart
                if kind_of(doc) == "Service" and name_of(doc) == dlq_target
            ]
            if dlq_services:
                dlq_pod = (((dlq_services[0].get("spec") or {}).get("template") or {}).get("spec") or {})
                dlq_containers = dlq_pod.get("containers") or [{}]
                dlq_env = env_map(dlq_containers[0])
                check(
                    f"{prefix} DLQ raw env needs postRenderer",
                    any((entry.get("valueFrom") or {}).get("fieldRef") for entry in dlq_env.values()),
                )
            post_dlqs = [
                doc
                for doc in postrendered
                if kind_of(doc) == "Service" and name_of(doc) == dlq_target
            ]
            check(
                f"{prefix} postrendered DLQ target patched",
                bool(post_dlqs) or not dlq_services,
                f"target={dlq_target}",
            )
            if post_dlqs:
                post_dlq_pod = (((post_dlqs[0].get("spec") or {}).get("template") or {}).get("spec") or {})
                post_dlq_containers = post_dlq_pod.get("containers") or [{}]
                post_dlq_env = env_map(post_dlq_containers[0])
                check(
                    f"{prefix} postrendered DLQ env stripped",
                    not any((entry.get("valueFrom") or {}).get("fieldRef") for entry in post_dlq_env.values()),
                    post_dlq_env,
                )
        else:
            check(f"{prefix} no kafka.sources values", not sources)
            check(f"{prefix} no postRenderers", not post_renderers)

        # ── ServiceAccount / RBAC ─────────────────────────────────────────
        sa_name = f"{args.svc}-sa"
        expected_sa = args.service_account or (sa_name if args.enable_service_account else "")
        check(
            f"{prefix} HelmRelease serviceAccountName value",
            app.get("serviceAccountName") == expected_sa if expected_sa else "serviceAccountName" not in app,
            app.get("serviceAccountName"),
        )
        check(
            f"{prefix} workload serviceAccountName",
            pod_spec.get("serviceAccountName") == expected_sa if expected_sa else "serviceAccountName" not in pod_spec,
            pod_spec.get("serviceAccountName"),
        )
        sa_post_patches = [
            patch
            for renderer in release.get("spec", {}).get("postRenderers") or []
            for patch in (renderer.get("kustomize") or {}).get("patches") or []
            if "serviceAccountName" in (patch.get("patch") or "")
        ]
        check(f"{prefix} no ServiceAccount postRenderer", not sa_post_patches, sa_post_patches)
        if args.enable_service_account:
            sas = [
                doc
                for doc in overlay
                if kind_of(doc) == "ServiceAccount" and name_of(doc) == sa_name
            ]
            check(
                f"{prefix} ServiceAccount present",
                len(sas) == 1,
                [name_of(doc) for doc in overlay if kind_of(doc) == "ServiceAccount"],
            )
            if sas:
                check(
                    f"{prefix} ServiceAccount namespace",
                    (sas[0].get("metadata") or {}).get("namespace") == namespaces[env],
                    (sas[0].get("metadata") or {}).get("namespace"),
                )
            expected_resources = [
                item.strip()
                for item in args.service_account_resources.split(",")
                if item.strip()
            ]
            expected_verbs = [
                item.strip()
                for item in args.service_account_verbs.split(",")
                if item.strip()
            ]
            expected_rules = [([args.service_account_api_group], expected_resources, expected_verbs)]
            binding_kind = "ClusterRoleBinding" if args.service_account_cluster_wide else "RoleBinding"
            role_kind = "ClusterRole" if args.service_account_cluster_wide else "Role"
            roles = [doc for doc in overlay if kind_of(doc) == role_kind]
            bindings = [doc for doc in overlay if kind_of(doc) == binding_kind]
            check(
                f"{prefix} {role_kind} present",
                len(roles) == 1 and name_of(roles[0]) == sa_name,
                [name_of(doc) for doc in roles],
            )
            check(
                f"{prefix} {binding_kind} present",
                len(bindings) == 1 and name_of(bindings[0]) == sa_name,
                [name_of(doc) for doc in bindings],
            )
            if args.service_account_cluster_wide:
                check(
                    f"{prefix} no namespaced Role/RoleBinding",
                    not any(kind_of(doc) in ("Role", "RoleBinding") for doc in overlay),
                )
            else:
                check(
                    f"{prefix} no ClusterRole/ClusterRoleBinding",
                    not any(kind_of(doc) in ("ClusterRole", "ClusterRoleBinding") for doc in overlay),
                )
                if roles:
                    check(
                        f"{prefix} Role namespace",
                        (roles[0].get("metadata") or {}).get("namespace") == namespaces[env],
                        (roles[0].get("metadata") or {}).get("namespace"),
                    )
            if roles:
                rules = []
                for rule in roles[0].get("rules") or []:
                    rules.append(
                        (
                            list(rule.get("apiGroups") or []),
                            list(rule.get("resources") or []),
                            list(rule.get("verbs") or []),
                        )
                    )
                check(f"{prefix} RBAC rules scoped", rules == expected_rules, rules)
            if bindings:
                role_ref = bindings[0].get("roleRef") or {}
                check(
                    f"{prefix} binding roleRef",
                    role_ref.get("kind") == role_kind and role_ref.get("name") == sa_name,
                    role_ref,
                )
                subjects = bindings[0].get("subjects") or []
                expected_subject = {
                    "kind": "ServiceAccount",
                    "name": sa_name,
                    "namespace": namespaces[env],
                }
                check(
                    f"{prefix} binding subject",
                    len(subjects) == 1 and subjects[0] == expected_subject,
                    subjects,
                )
            check(
                f"{prefix} workload uses ServiceAccount",
                pod_spec.get("serviceAccountName") == expected_sa,
                pod_spec.get("serviceAccountName"),
            )
            rbac_file = os.path.join(args.svc_dir, "deploy/base/rbac.yaml")
            check(f"{prefix} base rbac manifest exists", os.path.isfile(rbac_file))
        elif not args.service_account:
            check(
                f"{prefix} no ServiceAccount/RBAC resources",
                not any(
                    kind_of(doc)
                    in ("ServiceAccount", "Role", "RoleBinding", "ClusterRole", "ClusterRoleBinding")
                    for doc in overlay
                ),
            )
            check(
                f"{prefix} workload has no ServiceAccount override",
                "serviceAccountName" not in pod_spec,
                pod_spec.get("serviceAccountName"),
            )
            check(
                f"{prefix} base rbac manifest absent",
                not os.path.exists(os.path.join(args.svc_dir, "deploy/base/rbac.yaml")),
            )

        # ── Optional ServiceAccount ───────────────────────────────────────
        service_accounts = [
            doc for doc in overlay
            if kind_of(doc) == "ServiceAccount" and name_of(doc) == args.service_account
        ]
        if args.service_account:
            check(f"{prefix} ServiceAccount present", len(service_accounts) == 1, args.service_account)
            check(
                f"{prefix} ServiceAccount bound by chart value",
                pod_spec.get("serviceAccountName") == args.service_account,
                pod_spec.get("serviceAccountName"),
            )
        else:
            check(f"{prefix} no ServiceAccount", not service_accounts)

        # ── Per-env env/namespace contract ────────────────────────────────
        telemetry = (container_env.get("APP__TELEMETRY__SERVICE_NAME") or {}).get("value")
        expected_telemetry = f"{args.svc}-dev" if env == "dev" else args.svc
        check(f"{prefix} telemetry service name", telemetry == expected_telemetry, telemetry)

        redis_env = container_env.get("APP__REDIS__URL") or {}
        if not args.redis:
            check(f"{prefix} no Redis env", "APP__REDIS__URL" not in container_env)
        elif env == "dev":
            check(
                f"{prefix} dev Redis literal",
                str(redis_env.get("value", "")).startswith("redis://redis."),
                redis_env.get("value"),
            )
        else:
            redis_ref = secret_ref(redis_env)
            check(
                f"{prefix} project Redis secret ref",
                redis_ref.get("name") == f"{args.project}-secrets" and redis_ref.get("key") == "redis-url",
                redis_ref,
            )

        # ── No unrendered Liquid in rendered output ───────────────────────
        for rendered in (overlay_path, chart_path):
            text = open(rendered, encoding="utf-8").read()
            check(f"{prefix} no Liquid in {os.path.basename(rendered)}", LIQUID_OPEN not in text and LIQUID_TAG not in text)

    # ── Image updates ─────────────────────────────────────────────────────
    flux_path = os.path.join(args.render_dir, "flux.yaml")
    if args.image_updates:
        check("image updates flux render present", os.path.isfile(flux_path))
        if os.path.isfile(flux_path):
            try:
                flux = load_docs(flux_path)
                check("flux YAML parses", True)
            except Exception as exc:  # noqa: BLE001
                check("flux YAML parses", False, repr(exc))
                flux = []
            repositories = [doc for doc in flux if kind_of(doc) == "ImageRepository"]
            policies = [doc for doc in flux if kind_of(doc) == "ImagePolicy"]
            check("ImageRepository count", len(repositories) == 1, f"count={len(repositories)}")
            if repositories:
                repository = repositories[0]
                check("ImageRepository name", name_of(repository) == f"{args.project}-{args.svc}", name_of(repository))
                check("ImageRepository namespace", (repository.get("metadata") or {}).get("namespace") == "flux-system")
                check(
                    "ImageRepository image",
                    (repository.get("spec") or {}).get("image") == f"{args.registry}/{args.org}/{args.project}-{args.svc}",
                    (repository.get("spec") or {}).get("image"),
                )
            expected_policies = {f"{args.project}-{args.svc}", f"{args.project}-{args.svc}-release"}
            check(
                "ImagePolicy names",
                {name_of(policy) for policy in policies} == expected_policies,
                sorted(name_of(policy) for policy in policies),
            )
            check("no per-service ImageUpdateAutomation", not any(kind_of(doc) == "ImageUpdateAutomation" for doc in flux))
            marker = '{"$imagepolicy": "flux-system:%s-%s:tag"}' % (args.project, args.svc)
            check("image marker exact", marker in base_text, marker)
    else:
        check("no flux dir without image updates", not os.path.isdir(os.path.join(args.svc_dir, "deploy/flux")))

    # ── Service feature wiring ────────────────────────────────────────────
    service_manifest = os.path.join(args.svc_dir, "Cargo.toml")
    manifest_text = open(service_manifest, encoding="utf-8").read() if os.path.isfile(service_manifest) else ""
    expected_redis = f"redis feature enabled={bool(args.redis)}"
    check(
        f"{'service enables' if args.redis else 'service omits'} service-core redis feature",
        ('"redis"' in manifest_text) == bool(args.redis),
        expected_redis,
    )
    service_config = os.path.join(args.svc_dir, "config/default.toml")
    config_text = open(service_config, encoding="utf-8").read() if os.path.isfile(service_config) else ""
    check(
        f"{'service config has' if args.redis else 'service config omits'} [redis] table",
        ("[redis]" in config_text) == bool(args.redis),
        expected_redis,
    )

    # ── No unrendered Liquid in the generated service tree ────────────────
    leftovers = []
    for directory, _, files in os.walk(args.svc_dir):
        for filename in files:
            path = os.path.join(directory, filename)
            try:
                text = open(path, encoding="utf-8", errors="ignore").read()
            except OSError:
                continue
            if LIQUID_OPEN in text or LIQUID_TAG in text:
                leftovers.append(os.path.relpath(path, args.svc_dir))
    check("no unrendered Liquid in service tree", not leftovers, leftovers)

    # ── Snake-case normalisation ──────────────────────────────────────────
    if "_" in args.svc_slug:
        check("snake slug normalises to kebab", args.svc == args.svc_slug.replace("_", "-"), args.svc)
        for env in ENVS:
            overlay = load_docs(os.path.join(args.render_dir, env, "overlay.yaml"))
            bad = [name_of(doc) for doc in overlay if name_of(doc) and "_" in name_of(doc)]
            check(f"snake/{env} no underscore resource names", not bad, bad)
        check("snake HelmRelease kebab", f"name: {args.svc}" in base_text)
        check("snake image repository kebab", f"{args.project}-{args.svc}" in base_text)
        databases = [doc for doc in load_docs(os.path.join(args.render_dir, "dev", "overlay.yaml")) if kind_of(doc) == "Database"]
        if databases:
            check("snake Database spec.name keeps db_name", (databases[0].get("spec") or {}).get("name") == args.db_name, (databases[0].get("spec") or {}).get("name"))

    if failures:
        print(f"SUMMARY {args.name} failures={failures}")
        return 1
    print(f"PASS {args.name} variant")
    return 0


if __name__ == "__main__":
    sys.exit(main())
PY
}

run_verifier() {
	local render_dir="$1" platform_dir="$2"
	local kind="knative"
	[[ "$V_DEPLOY" == "1" ]] && kind="deployment"
	local base_hr="$platform_dir/deploy/base/helmrelease.yaml"
	local out rc
	if out="$(python3 "$WORKDIR/verify.py" \
		--name "$V_NAME" \
		--kind "$kind" \
		--svc "$SVC_NAME" \
		--svc-slug "$V_SVC_SLUG" \
		--svc-dir "$platform_dir" \
		--render-dir "$render_dir" \
		--base-hr "$base_hr" \
		--project "$V_PROJECT" \
		--registry "$IMAGE_REGISTRY" \
		--org "$GITHUB_ORG" \
		--db-name "$V_DB" \
		--redis "$V_REDIS" \
		--postgres "$V_PG" \
		--s3 "$V_S3" \
		--kafka-publish "$V_PUB" \
		--kafka-source "$V_SRC" \
		--flagger "$V_FLAGGER" \
		--image-updates "$V_IMG" \
		--pdb "$V_PDB" \
		--strategy "$V_STRATEGY" \
		--replicas "$V_REPLICAS" \
		--source-topic "$V_SOURCE_TOPIC" \
		--publish-topic "$V_PUBLISH_TOPIC" \
		--service-account "$V_SERVICE_ACCOUNT" \
		--ns-dev "$V_PROJECT-dev" \
		--ns-staging "$V_PROJECT-staging" \
		--ns-prod "$V_PROJECT-prod" \
		--kafka-dev "$KAFKA_DEV" \
		--kafka-staging "$KAFKA_STAGING" \
		--kafka-prod "$KAFKA_PROD" \
		--enable-service-account "$V_SA" \
		--service-account-cluster-wide "$V_SA_CLUSTER" \
		--service-account-api-group "$V_SA_API_GROUP" \
		--service-account-resources "$V_SA_RESOURCES" \
		--service-account-verbs "$V_SA_VERBS" \
		2>&1)"; then
		rc=0
	else
		rc=$?
	fi
	printf '%s\n' "$out"
	local p f
	p="$(printf '%s\n' "$out" | grep -c '^PASS ' || true)"
	f="$(printf '%s\n' "$out" | grep -c '^FAIL ' || true)"
	PASS=$((PASS + p))
	FAIL=$((FAIL + f))
	if [[ "$rc" -eq 0 ]]; then
		printf 'PASS variant %s (%s checks)\n' "$V_NAME" "$p"
	else
		printf 'FAIL variant %s (%s checks, %s failures)\n' "$V_NAME" "$p" "$f" >&2
	fi
}

# ── Variant driver ────────────────────────────────────────────────────────

run_variant() {
	VARIANTS=$((VARIANTS + 1))
	SVC_NAME="${V_SVC_SLUG//_/-}"
	V_REDIS_BOOL="$(bool "$V_REDIS")"
	V_PG_BOOL="$(bool "$V_PG")"
	V_S3_BOOL="$(bool "$V_S3")"
	V_PUB_BOOL="$(bool "$V_PUB")"
	V_SRC_BOOL="$(bool "$V_SRC")"
	V_DEPLOY_BOOL="$(bool "$V_DEPLOY")"
	V_FLAGGER_BOOL="$(bool "$V_FLAGGER")"
	V_IMG_BOOL="$(bool "$V_IMG")"
	V_PDB_BOOL="$(if [[ "$V_PDB" == "on" ]]; then printf 'true'; else printf 'false'; fi)"
	V_SA_BOOL="$(bool "$V_SA")"
	V_SA_CLUSTER_BOOL="$(bool "$V_SA_CLUSTER")"
	V_PDB_BOOL="true"
	[[ "$V_PDB" == "off" ]] && V_PDB_BOOL="false"
	[[ -n "$V_SOURCE_TOPIC" ]] || V_SOURCE_TOPIC="$SVC_NAME-events"
	[[ -n "$V_PUBLISH_TOPIC" ]] || V_PUBLISH_TOPIC="$SVC_NAME-events"

	local values="$WORKDIR/values/$V_NAME.toml"
	local platform_dir="$V_PLATFORM/services/$V_SVC_DIR"
	local render_dir="$WORKDIR/renders/$V_NAME"
	mkdir -p "$render_dir"
	write_service_values "$values"

	if ! gen_service "$V_PLATFORM" "$V_SVC_DIR" "$V_SVC_SLUG" "$values"; then
		fail "variant $V_NAME (generation)"
		return
	fi

	if ! render_variant "$V_PLATFORM" "$V_SVC_DIR" "$render_dir"; then
		fail "variant $V_NAME (render)"
		return
	fi

	run_verifier "$render_dir" "$platform_dir"
}

# v <name> <platform> <svc-dir> <svc-slug> <project> <db> <pg> <s3> <pub> <src> <deploy> <flagger> <img> <pdb> [redis] [strategy]
v() {
	V_NAME="$1"
	V_PLATFORM="$2"
	V_SVC_DIR="$3"
	V_SVC_SLUG="$4"
	V_PROJECT="$5"
	V_DB="$6"
	V_PG="$7"
	V_S3="$8"
	V_PUB="$9"
	V_SRC="${10}"
	V_DEPLOY="${11}"
	V_FLAGGER="${12}"
	V_IMG="${13}"
	V_PDB="${14}"
	V_REDIS="${15:-1}"
	V_STRATEGY="${16:-RollingUpdate}"
	V_SA="${17:-0}"
	V_SA_CLUSTER="${18:-0}"
	V_SA_API_GROUP="${19:-}"
	V_SA_RESOURCES="${20:-configmaps}"
	V_SA_VERBS="${21:-get,list,watch}"
	V_SOURCE_TOPIC="${22:-}"
	V_SERVICE_ACCOUNT="${23:-}"
	V_REPLICAS="${24:-}"
	V_PUBLISH_TOPIC="${25:-}"
	run_variant
}

# ── Main ──────────────────────────────────────────────────────────────────

printf 'Service render matrix (no cluster)\n'
printf '  template: %s\n' "$TEMPLATE_PATH"
printf '  workdir:  %s\n' "$WORKDIR"

write_verifier

PLATFORM_TEMPLATE="$(prepare_platform_template "$PLATFORM_TEMPLATE")"
printf '  platform snapshot: %s\n' "$PLATFORM_TEMPLATE"

FULL_PLATFORM="$WORKDIR/platform/test-app-full"
KAFKA_OFF_PLATFORM="$WORKDIR/platform/test-app-kafka-off"

write_platform_values "$WORKDIR/values/platform-full.toml" "test-app-full" true true
write_platform_values "$WORKDIR/values/platform-kafka-off.toml" "test-app-kafka-off" false false

gen_platform "test-app-full" "$WORKDIR/values/platform-full.toml" "$FULL_PLATFORM"
gen_platform "test-app-kafka-off" "$WORKDIR/values/platform-kafka-off.toml" "$KAFKA_OFF_PLATFORM"

CHART_DIR="$FULL_PLATFORM/deploy/chart"
if ! helm dependency build "$CHART_DIR" >"$WORKDIR/helm-dependency.log" 2>&1; then
	tail -40 "$WORKDIR/helm-dependency.log" >&2
	die "helm dependency build failed for $CHART_DIR"
fi

# Knative x optional infrastructure.
v knative-none "$FULL_PLATFORM" svc-knative-none svc-knative-none test-app-full svc_knative_none 0 0 0 0 0 0 0 off
v knative-postgres "$FULL_PLATFORM" svc-knative-pg svc-knative-pg test-app-full svc_knative_pg 1 0 0 0 0 0 0 off
v knative-s3 "$FULL_PLATFORM" svc-knative-s3 svc-knative-s3 test-app-full svc_knative_s3 0 1 0 0 0 0 0 off
v knative-kafka-publish "$FULL_PLATFORM" svc-knative-pub svc-knative-pub test-app-full svc_knative_pub 0 0 1 0 0 0 0 off
v knative-kafka-source "$FULL_PLATFORM" svc-knative-src svc-knative-src test-app-full svc_knative_src 0 0 1 1 0 0 0 off
v knative-kafka-split-topics "$FULL_PLATFORM" svc-knative-split svc-knative-split test-app-full svc_knative_split 0 0 1 1 0 0 0 off 1 RollingUpdate 0 0 "" "configmaps" "get,list,watch" "orders-events" "" "" "payments-events"
v knative-long-source "$FULL_PLATFORM" svc-long-topic svc-long-topic test-app-full svc_long_topic 0 0 0 1 0 0 0 off 1 RollingUpdate 0 0 "" "configmaps" "get,list,watch" "orders-events-topic-that-is-longer-than-forty-three-chars" "long-runner"
v knative-flagger "$FULL_PLATFORM" svc-knative-canary svc-knative-canary test-app-full svc_knative_canary 0 0 0 0 0 1 0 off
v knative-service-account "$FULL_PLATFORM" svc-knative-sa svc-knative-sa test-app-full svc_knative_sa 0 0 0 0 0 0 0 off 1 RollingUpdate 1 0 "" "configmaps,pods" "get,list,watch"
v knative-service-account-cluster "$FULL_PLATFORM" svc-knative-sa-cluster svc-knative-sa-cluster test-app-full svc_knative_sa_cluster 0 0 0 0 0 0 0 off 1 RollingUpdate 1 1 "" "pods" "get"
v knative-kafka-source-sa "$FULL_PLATFORM" svc-knative-src-sa svc-knative-src-sa test-app-full svc_knative_src_sa 0 0 1 1 0 0 0 off 1 RollingUpdate 1 0 "" "configmaps" "get,list"
v knative-service-account-explicit "$FULL_PLATFORM" svc-knative-sa-explicit svc-knative-sa-explicit test-app-full svc_knative_sa_explicit 0 0 0 0 0 0 0 off 1 RollingUpdate 1 0 "" "configmaps" "get,list,watch" "" "explicit-sa"

# Deployment x optional infrastructure, including PDB on/off and Recreate.
v deploy-pdb-on "$FULL_PLATFORM" svc-deploy-pdb svc-deploy-pdb test-app-full svc_deploy_pdb 0 0 0 0 1 0 0 on
v deploy-pdb-off "$FULL_PLATFORM" svc-deploy-nopdb svc-deploy-nopdb test-app-full svc_deploy_nopdb 0 0 0 0 1 0 0 off
v deploy-recreate "$FULL_PLATFORM" svc-deploy-recreate svc-deploy-recreate test-app-full svc_deploy_recreate 0 0 0 0 1 0 0 off 1 Recreate
v deploy-postgres "$FULL_PLATFORM" svc-deploy-pg svc-deploy-pg test-app-full svc_deploy_pg 1 0 0 0 1 0 0 on
v deploy-s3 "$FULL_PLATFORM" svc-deploy-s3 svc-deploy-s3 test-app-full svc_deploy_s3 0 1 0 0 1 0 0 on
v deploy-kafka-publish "$FULL_PLATFORM" svc-deploy-pub svc-deploy-pub test-app-full svc_deploy_pub 0 0 1 0 1 0 0 on
v deploy-service-account "$FULL_PLATFORM" svc-deploy-sa svc-deploy-sa test-app-full svc_deploy_sa 0 0 0 0 1 0 0 on 1 RollingUpdate 1 0 "apps" "deployments" "get,list"
v deploy-replicas-one "$FULL_PLATFORM" svc-deploy-one svc-deploy-one test-app-full svc_deploy_one 0 0 0 0 1 0 0 on 1 RollingUpdate 0 0 "" "configmaps" "get,list,watch" "" "" "1"

# Limitation: Deployment + kafka_source + flagger must render publisher-only.
v deploy-kafka-source-limited "$FULL_PLATFORM" svc-deploy-src svc-deploy-src test-app-full svc_deploy_src 0 0 1 1 1 1 0 on

# feature_kafka=false platform + kafka publish (publisher-only).
v kafka-off-platform-publish "$KAFKA_OFF_PLATFORM" svc-kafka-off-pub svc-kafka-off-pub test-app-kafka-off svc_kafka_off_pub 0 0 1 0 0 0 0 off

# Snake-case input normalisation (service_slug keeps underscores, K8s names do not).
v snake-case "$FULL_PLATFORM" orders-api orders_api test-app-full orders_api 1 0 0 0 0 0 0 off 1 RollingUpdate 1 0 "" "configmaps" "get"

# Image-update resources.
v image-updates "$FULL_PLATFORM" svc-image-updates svc-image-updates test-app-full svc_image_updates 1 0 0 0 0 0 1 off

# Redis-enabled platform, service opting out of Redis reuse.
v no-redis "$FULL_PLATFORM" svc-no-redis svc-no-redis test-app-full svc_no_redis 0 0 0 0 0 0 0 off 0

# ── Negative check: the wrapper forces kafka_source off for Deployment ────
add_service_out="$(
	cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
		--name probe --workload deployment --kafka-publish --kafka-source --dry-run 2>&1
)" || true
if [[ "$add_service_out" == *"kafka_source forced off"* ]]; then
	pass "negative add-service forces kafka_source off for Deployment"
else
	fail "negative add-service forces kafka_source off for Deployment"
fi
if grep -Eq 'kafka_source[[:space:]]*=[[:space:]]*false' <<<"$add_service_out"; then
	pass "negative add-service reports kafka_source=false"
else
	fail "negative add-service reports kafka_source=false"
fi
if grep -Eq 'workload_deployment[[:space:]]*=[[:space:]]*true' <<<"$add_service_out"; then
	pass "negative add-service reports workload_deployment=true"
else
	fail "negative add-service reports workload_deployment=true"
fi

# ── Collision safety: existing manifests, --force override, clean names ───
cat >"$FULL_PLATFORM/deploy/base/legacy-collision-probe.yaml" <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: legacy-processor
  namespace: default
EOF

collision_out="$(
	cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
		--name legacy-processor --dry-run 2>&1
)" && collision_rc=0 || collision_rc=$?
if [[ "$collision_rc" -ne 0 ]] &&
	grep -q "resource-name collision" <<<"$collision_out" &&
	grep -q "legacy-collision-probe.yaml" <<<"$collision_out" &&
	grep -q -- "--force" <<<"$collision_out"; then
	pass "add-service refuses a collision with an existing manifest"
else
	fail "add-service did not refuse an existing-manifest collision"
	printf '%s\n' "$collision_out" >&2
fi

force_out="$(
	cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
		--name legacy-processor --dry-run --force 2>&1
)" && force_rc=0 || force_rc=$?
if [[ "$force_rc" -eq 0 ]] &&
	grep -q "may be pruned" <<<"$force_out" &&
	grep -q -- "--force" <<<"$force_out"; then
	pass "add-service --force proceeds with a pruning warning"
else
	fail "add-service --force did not warn and continue on a collision"
	printf '%s\n' "$force_out" >&2
fi

clean_out="$(
	cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
		--name fresh-service --dry-run 2>&1
)" && clean_rc=0 || clean_rc=$?
if [[ "$clean_rc" -eq 0 ]] &&
	grep -q "No resource-name collisions detected" <<<"$clean_out"; then
	pass "add-service allows a non-colliding service name"
else
	fail "add-service rejected or misreported a non-colliding service name"
	printf '%s\n' "$clean_out" >&2
fi
rm -f "$FULL_PLATFORM/deploy/base/legacy-collision-probe.yaml"
add_service_flags_out="$(
	cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
		--name probe --workload deployment --workload-strategy Recreate \
		--disable-pdb --dry-run 2>&1
)" || true
if grep -Eq 'workload_strategy_type[[:space:]]*=[[:space:]]*Recreate' <<<"$add_service_flags_out"; then
	pass "add-service reports workload_strategy_type=Recreate"
else
	fail "add-service reports workload_strategy_type=Recreate"
fi
if grep -Eq 'workload_pdb_enabled[[:space:]]*=[[:space:]]*false' <<<"$add_service_flags_out"; then
	pass "add-service reports workload_pdb_enabled=false"
else
	fail "add-service reports workload_pdb_enabled=false"
fi
# ── ServiceAccount opt-in dry-run and validation ──────────────────────────
add_service_sa_out="$(
	cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
		--name probe-sa --enable-service-account \
		--service-account-cluster-wide \
		--service-account-api-group apps \
		--service-account-resources deployments,statefulsets \
		--service-account-verbs get,list,watch --dry-run 2>&1
)" || true
add_service_sa_flat="$(printf '%s\n' "$add_service_sa_out" | sed 's/[[:space:]]*\[[^]]*\]$//')"
for pair in \
	'enable_service_account=true' \
	'service_account_cluster_wide=true' \
	'service_account_api_group=apps' \
	'service_account_resources=deployments,statefulsets' \
	'service_account_verbs=get,list,watch'; do
	sa_key="${pair%%=*}"
	sa_value="${pair#*=}"
	if grep -Eq "^${sa_key}[[:space:]]*=[[:space:]]*${sa_value}[[:space:]]*$" <<<"$add_service_sa_flat"; then
		pass "dry-run reports $pair"
	else
		fail "dry-run reports $pair"
	fi
done

if (cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
	--name probe-sa-bad --service-account-cluster-wide --dry-run >/dev/null 2>&1); then
	fail "cluster-wide RBAC without --enable-service-account should fail"
else
	pass "cluster-wide RBAC requires --enable-service-account"
fi

if (cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
	--name probe-sa-bad2 --enable-service-account \
	--service-account-resources '*' --dry-run >/dev/null 2>&1); then
	fail "wildcard RBAC resource should be rejected"
else
	pass "wildcard RBAC resource is rejected"
fi

# An empty separate argument selects the core API group (help/docs contract).
if (cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
	--name probe-sa-core --enable-service-account \
	--service-account-api-group '' --dry-run >"$WORKDIR/probe-sa-core.out" 2>&1); then
	if grep -Eq '^service_account_api_group[[:space:]]*=[[:space:]]*<core>[[:space:]]' "$WORKDIR/probe-sa-core.out"; then
		pass "empty --service-account-api-group selects the core group"
	else
		fail "empty --service-account-api-group selects the core group"
	fi
else
	fail "empty --service-account-api-group was rejected"
fi

# ── RBAC namespace patches survive removal of the overlay transformer (#271) ─
for _sa_svc in svc-knative-sa svc-knative-sa-cluster svc-deploy-sa; do
	_sa_src="$FULL_PLATFORM/services/$_sa_svc/deploy"
	[[ -d "$_sa_src" ]] || continue
	_sa_dst="$WORKDIR/no-namespace/$_sa_svc/deploy"
	rm -rf "$WORKDIR/no-namespace/$_sa_svc"
	mkdir -p "$_sa_dst"
	cp -R "$_sa_src/." "$_sa_dst/"
	_sa_cluster=0
	[[ "$_sa_svc" == *-cluster ]] && _sa_cluster=1
	for _env in dev staging prod; do
		_ov="$_sa_dst/overlays/$_env/kustomization.yaml"
		yq -i 'del(.namespace)' "$_ov"
		_rendered="$WORKDIR/no-namespace/$_sa_svc-$_env.yaml"
		if ! kubectl kustomize "$_sa_dst/overlays/$_env" >"$_rendered" 2>"$_rendered.err"; then
			fail "$_sa_svc/$_env renders without namespace transformer"
			continue
		fi
		_expected="test-app-full-$_env"
		_sa_ns="$(yq 'select(.kind == "ServiceAccount") | .metadata.namespace' "$_rendered" | head -n1)"
		if [[ "$_sa_ns" == "$_expected" ]]; then
			pass "$_sa_svc/$_env ServiceAccount namespace without transformer"
		else
			fail "$_sa_svc/$_env ServiceAccount namespace without transformer (got '$_sa_ns')"
		fi
		if (( _sa_cluster == 0 )); then
			_role_ns="$(yq 'select(.kind == "Role") | .metadata.namespace' "$_rendered" | head -n1)"
			_binding_ns="$(yq 'select(.kind == "RoleBinding") | .metadata.namespace' "$_rendered" | head -n1)"
			if [[ "$_role_ns" == "$_expected" && "$_binding_ns" == "$_expected" ]]; then
				pass "$_sa_svc/$_env Role/RoleBinding namespace without transformer"
			else
				fail "$_sa_svc/$_env Role/RoleBinding namespace without transformer (Role='$_role_ns' RoleBinding='$_binding_ns')"
			fi
		else
			_subject_ns="$(yq 'select(.kind == "ClusterRoleBinding") | .subjects[0].namespace' "$_rendered" | head -n1)"
			if [[ "$_subject_ns" == "$_expected" ]]; then
				pass "$_sa_svc/$_env ClusterRoleBinding subject namespace without transformer"
			else
				fail "$_sa_svc/$_env ClusterRoleBinding subject namespace without transformer (got '$_subject_ns')"
			fi
		fi
	done
done

add_topic_out="$(
	cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
		--name probe-topic --workload knative --kafka-publish --kafka-source \
		--kafka-topic shared-events --kafka-publish-topic orders-events \
		--kafka-source-topic tofu-events --dry-run 2>&1
)" || true
if [[ "$add_topic_out" == *"Topic 'orders-events' was not found"* &&
	"$add_topic_out" == *"Topic 'tofu-events' was not found"* ]]; then
	pass "add-service dry-run reports both effective Kafka topics"
else
	fail "add-service dry-run reports both effective Kafka topics"
fi
if [[ "$add_topic_out" == *"--topic probe-topic-events"* ||
	"$add_topic_out" == *"Topic 'shared-events' was not found"* ]]; then
	fail "add-service dry-run uses derived/shared topic instead of overrides"
else
	pass "add-service dry-run omits derived/shared topic when overrides are set"
fi
if grep -Eq 'kafka_publish_topic[[:space:]]*=[[:space:]]*orders-events' <<<"$add_topic_out" &&
	grep -Eq 'kafka_source_topic[[:space:]]*=[[:space:]]*tofu-events' <<<"$add_topic_out"; then
	pass "add-service dry-run reports independent publish/source topics"
else
	fail "add-service dry-run reports independent publish/source topics"
fi

add_source_only_out="$(
	cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
		--name probe-source --workload knative --kafka-source \
		--kafka-source-topic tofu-events --dry-run 2>&1
)" || true
if [[ "$add_source_only_out" == *"Topic 'tofu-events' was not found"* &&
	"$add_source_only_out" != *"Topic 'probe-source-events'"* ]]; then
	pass "add-service dry-run source-only uses --kafka-source-topic"
else
	fail "add-service dry-run source-only uses --kafka-source-topic"
fi

add_sanitized_out="$(
	cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
		--name probe-sanitized --workload knative --kafka-source \
		--kafka-source-topic Events --dry-run 2>&1
)" || true
if [[ "$add_sanitized_out" == *"Topic 'Events' already appears in the local manifests"* ]]; then
	pass "add-service dry-run looks up sanitized kafka.sources key"
else
	fail "add-service dry-run looks up sanitized kafka.sources key"
fi

add_replicas_one_out="$(
	cd "$FULL_PLATFORM" && bash scripts/add-service.sh \
		--name probe-replicas --workload deployment --replicas 1 --dry-run 2>&1
)" || true
if [[ "$add_replicas_one_out" == *"pdb_enabled forced off"* &&
	"$add_replicas_one_out" == *"pdb_enabled"*"false"*"[derived]"* ]]; then
	pass "add-service dry-run auto-disables PDB for --replicas 1"
else
	fail "add-service dry-run auto-disables PDB for --replicas 1"
fi

# ── add-service option flags (Kafka targets, replicas, PDB, ServiceAccount) ─
echo
echo "Testing add-service option flags"

ADD_OPT_DIR="$WORKDIR/add-service-options"
mkdir -p "$ADD_OPT_DIR"

run_add_service_opt() {
	local slug="$1"
	shift
	local log="$ADD_OPT_DIR/$slug.log"
	if ( cd "$FULL_PLATFORM" && \
		TEMPLATE_GIT_URL="$TEMPLATE_PATH" SERVICE_TEMPLATE_REF=main \
		bash scripts/add-service.sh "$@" >"$log" 2>&1 ); then
		pass "add-service option flags: $slug generated"
		return 0
	fi
	tail -40 "$log" >&2
	fail "add-service option flags: $slug generation"
	return 1
}

if run_add_service_opt svc-added-knative \
	--name svc-added-knative --workload knative --no-postgres --no-s3 \
	--kafka-publish --kafka-source --kafka-topic shared-events \
	--kafka-publish-topic orders-events \
	--kafka-source-topic tofu-approvals --kafka-consumer-group shared-consumers \
	--service-account orders-runner; then
	K_ADD="$FULL_PLATFORM/services/svc-added-knative"
	K_HR="$K_ADD/deploy/base/helmrelease.yaml"
	if python3 - "$K_ADD/.cargo-generate/values.toml" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    v = tomllib.load(fh)["values"]
assert v["kafka_topic"] == "shared-events", v["kafka_topic"]
assert v["kafka_publish_topic"] == "orders-events", v["kafka_publish_topic"]
assert v["kafka_source_topic"] == "tofu-approvals", v["kafka_source_topic"]
assert v["kafka_consumer_group"] == "shared-consumers", v["kafka_consumer_group"]
assert v["service_account"] == "orders-runner", v["service_account"]
assert v["pdb_enabled"] is True, v["pdb_enabled"]
assert v["replicas"] == "", v["replicas"]
PY
	then
		pass "add-service option flags: knative snapshot preserved"
	else
		fail "add-service option flags: knative snapshot preserved"
	fi
	if [[ "$(yq -r '.spec.values.kafka.sources."tofu-approvals".topic' "$K_HR")" == "tofu-approvals" ]] &&
		[[ "$(yq -r '.spec.values.kafka.sources."tofu-approvals".consumerGroup' "$K_HR")" == "shared-consumers" ]]; then
		pass "add-service option flags: KafkaSource topic/group threaded"
	else
		fail "add-service option flags: KafkaSource topic/group threaded"
	fi
	if yq -r '.spec.postRenderers[].kustomize.patches[].target.name' "$K_HR" 2>/dev/null |
		grep -qx 'svc-added-knative-tofu-approvals-dlq'; then
		pass "add-service option flags: DLQ target matches source topic"
	else
		fail "add-service option flags: DLQ target matches source topic"
	fi
	if [[ "$(yq -r '.spec.values.services.app.serviceAccountName // ""' "$K_HR")" == "orders-runner" ]]; then
		pass "add-service option flags: native Knative ServiceAccount value"
	else
		fail "add-service option flags: native Knative ServiceAccount value"
	fi
	if ! yq -r '.spec.postRenderers // [] | .[].kustomize.patches[]?.patch // ""' "$K_HR" 2>/dev/null |
		grep -q 'serviceAccountName'; then
		pass "add-service option flags: no Knative ServiceAccount postRenderer"
	else
		fail "add-service option flags: no Knative ServiceAccount postRenderer"
	fi
	if [[ -f "$K_ADD/deploy/base/serviceaccount.yaml" ]] &&
		[[ "$(yq -r '.metadata.name' "$K_ADD/deploy/base/serviceaccount.yaml")" == "orders-runner" ]]; then
		pass "add-service option flags: ServiceAccount manifest rendered"
	else
		fail "add-service option flags: ServiceAccount manifest rendered"
	fi
	if grep -qF 'topic = "orders-events"' "$K_ADD/config/default.toml" &&
		grep -qF 'topic = "orders-events"' "$K_ADD/config/development.toml" &&
		grep -qF 'topic = "orders-events"' "$K_ADD/config/production.toml" &&
		! grep -qF 'topic = "tofu-approvals"' "$K_ADD/config/default.toml"; then
		pass "add-service option flags: publisher config uses --kafka-publish-topic"
	else
		fail "add-service option flags: publisher config uses --kafka-publish-topic"
	fi
	if ! grep -qF 'kafka_publish_topic = "orders-events"' "$K_ADD/deploy/base/helmrelease.yaml" 2>/dev/null &&
		! grep -qF 'orders-events' "$K_HR"; then
		pass "add-service option flags: service HelmRelease does not wire publish topic as a source"
	else
		fail "add-service option flags: service HelmRelease wires publish topic as a source"
	fi
fi

if run_add_service_opt svc-added-deploy \
	--name svc-added-deploy --workload deployment --no-postgres --no-s3 \
	--kafka-publish --kafka-topic deploy-events \
	--kafka-consumer-group deploy-consumers \
	--replicas 4 --disable-pdb --service-account worker-runner; then
	D_ADD="$FULL_PLATFORM/services/svc-added-deploy"
	D_HR="$D_ADD/deploy/base/helmrelease.yaml"
	if python3 - "$D_ADD/.cargo-generate/values.toml" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    v = tomllib.load(fh)["values"]
assert v["workload_deployment"] is True, v["workload_deployment"]
assert v["kafka_topic"] == "deploy-events", v["kafka_topic"]
assert v["kafka_publish_topic"] == "deploy-events", v["kafka_publish_topic"]
assert v["kafka_source_topic"] == "deploy-events", v["kafka_source_topic"]
assert v["kafka_consumer_group"] == "deploy-consumers", v["kafka_consumer_group"]
assert v["replicas"] == "4", v["replicas"]
assert v["pdb_enabled"] is False, v["pdb_enabled"]
assert v["service_account"] == "worker-runner", v["service_account"]
PY
	then
		pass "add-service option flags: deployment snapshot preserved"
	else
		fail "add-service option flags: deployment snapshot preserved"
	fi
	if [[ "$(yq -r '.spec.values.services.app.workload.replicas' "$D_HR")" == "4" ]] &&
		[[ "$(yq -r '.spec.values.services.app.podDisruptionBudget.enabled' "$D_HR")" == "false" ]]; then
		pass "add-service option flags: base replicas/PDB values"
	else
		fail "add-service option flags: base replicas/PDB values"
	fi
	if [[ "$(yq -r '.spec.values.services.app.serviceAccountName // ""' "$D_HR")" == "worker-runner" ]]; then
		pass "add-service option flags: native Deployment ServiceAccount value"
	else
		fail "add-service option flags: native Deployment ServiceAccount value"
	fi
	if [[ "$(yq -r '.spec.postRenderers // [] | length' "$D_HR")" == "0" ]]; then
		pass "add-service option flags: Deployment ServiceAccount needs no postRenderer"
	else
		fail "add-service option flags: Deployment ServiceAccount needs no postRenderer"
	fi
fi

# Render the two add-service outputs and verify the resulting manifests.
for _slug in svc-added-knative svc-added-deploy; do
	_svc="$FULL_PLATFORM/services/$_slug"
	[[ -d "$_svc" ]] || continue
	for _env in dev staging prod; do
		_dir="$ADD_OPT_DIR/render/$_slug/$_env"
		mkdir -p "$_dir"
		if ! kubectl kustomize "$_svc/deploy/overlays/$_env" \
			>"$_dir/overlay.yaml" 2>"$_dir/kustomize.err"; then
			fail "add-service option flags: $_slug/$_env kustomize render"
			continue
		fi
		_ns="$(yq -r 'select(.kind == "HelmRelease") | .metadata.namespace' "$_dir/overlay.yaml")"
		yq 'select(.kind == "HelmRelease") | .spec.values' "$_dir/overlay.yaml" >"$_dir/values.yaml"
		if ! helm template "$_slug" "$CHART_DIR" -f "$_dir/values.yaml" \
			--namespace "$_ns" --kube-version 1.32.0 \
			>"$_dir/chart.yaml" 2>"$_dir/helm.err"; then
			fail "add-service option flags: $_slug/$_env helm render"
			continue
		fi
		pass "add-service option flags: $_slug/$_env rendered"
	done
done

if [[ -f "$ADD_OPT_DIR/render/svc-added-knative/dev/chart.yaml" ]]; then
	K_CHART="$ADD_OPT_DIR/render/svc-added-knative/dev/chart.yaml"
	K_OVERLAY="$ADD_OPT_DIR/render/svc-added-knative/dev/overlay.yaml"
	if [[ "$(yq -r 'select(.kind == "KafkaSource") | .spec.topics[0]' "$K_CHART")" == "tofu-approvals" ]] &&
		[[ "$(yq -r 'select(.kind == "KafkaSource") | .spec.consumerGroup' "$K_CHART")" == "shared-consumers" ]] &&
		! yq -r 'select(.kind == "KafkaSource") | .spec.topics[]' "$K_CHART" | grep -qx 'orders-events'; then
		pass "add-service option flags: rendered KafkaSource consumes source topic only"
	else
		fail "add-service option flags: rendered KafkaSource consumes source topic only"
	fi
	if [[ "$(yq -r 'select(.kind == "Service" and .metadata.name == "svc-added-knative-tofu-approvals-dlq") | .metadata.name' "$K_CHART")" == "svc-added-knative-tofu-approvals-dlq" ]]; then
		pass "add-service option flags: rendered DLQ Service"
	else
		fail "add-service option flags: rendered DLQ Service"
	fi
	if [[ "$(yq -r 'select(.kind == "ServiceAccount") | .metadata.name' "$K_OVERLAY")" == "orders-runner" ]]; then
		pass "add-service option flags: rendered ServiceAccount overlay object"
	else
		fail "add-service option flags: rendered ServiceAccount overlay object"
	fi
fi

for _env in dev staging prod; do
	_dchart="$ADD_OPT_DIR/render/svc-added-deploy/$_env/chart.yaml"
	_doverlay="$ADD_OPT_DIR/render/svc-added-deploy/$_env/overlay.yaml"
	[[ -f "$_dchart" ]] || continue
	if [[ "$(yq -r 'select(.kind == "Deployment") | .spec.replicas' "$_dchart")" == "4" ]]; then
		pass "add-service option flags: deploy/$_env replicas 4"
	else
		fail "add-service option flags: deploy/$_env replicas 4"
	fi
	if [[ -z "$(yq -r 'select(.kind == "PodDisruptionBudget") | .metadata.name' "$_dchart")" ]]; then
		pass "add-service option flags: deploy/$_env PDB disabled"
	else
		fail "add-service option flags: deploy/$_env PDB disabled"
	fi
	if [[ "$(yq -r 'select(.kind == "ServiceAccount") | .metadata.name' "$_doverlay")" == "worker-runner" ]]; then
		pass "add-service option flags: deploy/$_env ServiceAccount object"
	else
		fail "add-service option flags: deploy/$_env ServiceAccount object"
	fi
done

printf '\nTOTAL variants=%s pass=%s fail=%s\n' "$VARIANTS" "$PASS" "$FAIL"
if [[ "$FAIL" -ne 0 ]]; then
	exit 1
fi
if [[ "$VARIANTS" -lt 8 ]]; then
	printf 'FAIL matrix covers %s variants (need >= 8)\n' "$VARIANTS" >&2
	exit 1
fi
printf 'PASS render matrix (%s variants)\n' "$VARIANTS"
