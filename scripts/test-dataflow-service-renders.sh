#!/usr/bin/env bash
#
# test-dataflow-service-renders.sh - generation and render matrix for the
# Timely Dataflow sub-template and add-dataflow-service.sh wrapper.
#
# Template-only; not shipped to generated projects.
#
# Usage:
#   bash scripts/test-dataflow-service-renders.sh
#
# Environment:
#   WORKDIR           Fixture directory (default: mktemp under /tmp)
#   KEEP_WORKDIR=1    Keep the fixture directory
#   RUN_CARGO_CHECK   Run cargo check on generated services (default: 1)
#   CHECK_LAKEHOUSE   Also run cargo check on the lakehouse variant (default: 0)
#
# Requires: bash, cargo/cargo-generate >= 0.23.14, helm, kubectl (kustomize),
# yq v4, python3 with PyYAML. No Kubernetes cluster is contacted.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname -- "$SCRIPT_DIR")"
PLATFORM_TEMPLATE="${PLATFORM_TEMPLATE:-$ROOT}"
TEMPLATE_PATH="${TEMPLATE_PATH:-$ROOT/dataflow-template}"
KEEP_WORKDIR="${KEEP_WORKDIR:-0}"
RUN_CARGO_CHECK="${RUN_CARGO_CHECK:-1}"
CHECK_LAKEHOUSE="${CHECK_LAKEHOUSE:-0}"

if [[ -z "${WORKDIR:-}" ]]; then
	WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/dataflow-renders.XXXXXX")"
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

for tool in cargo helm kubectl python3 yq tar; do
	have "$tool" || die "$tool is required"
done
cargo generate --version >/dev/null 2>&1 || die "cargo-generate >= 0.23.14 is required"
python3 -c 'import yaml' >/dev/null 2>&1 || die "python3 PyYAML is required"
[[ -f "$TEMPLATE_PATH/cargo-generate.toml" ]] || die "dataflow-template not found at $TEMPLATE_PATH"
[[ -f "$PLATFORM_TEMPLATE/cargo-generate.toml" ]] || die "platform template not found at $PLATFORM_TEMPLATE"

IMAGE_REGISTRY="ghcr.io"
GITHUB_ORG="enchantednatures"
KAFKA_DEV="kafka.kafka-dev.svc.cluster.local:9092"
KAFKA_STAGING="kafka.staging.svc.cluster.local:9093"
KAFKA_PROD="kafka.prod.svc.cluster.local:9094"

# Snapshot the platform template into a non-git directory so uncommitted local
# changes are exercised and no test harness leaks into the generated project.
SNAP="$WORKDIR/platform-template"
mkdir -p "$SNAP"
tar -C "$PLATFORM_TEMPLATE" \
	--exclude='./.git' --exclude='./target' --exclude='./generated' \
	--exclude='./scripts/test-service-renders.sh' \
	--exclude='./scripts/test-dataflow-service-renders.sh' \
	-cf - . | tar -x -C "$SNAP"
rm -f "$SNAP/scripts/test-service-renders.sh" "$SNAP/scripts/test-dataflow-service-renders.sh"

cat >"$WORKDIR/platform-values.toml" <<EOF
[values]
project_name = "df-test"
project_author = "CI Bot <ci@github.com>"
template_repo_url = "$SNAP"
template_ref = "main"
workload_type = "Knative"
feature_s3 = true
feature_gravitino = false
feature_postgres = false
feature_kafka = true
feature_flagger = false
feature_keda = false
feature_cron = false
event_source_kafka = true
enable_image_updates = true
target_namespace = "default"
github_org = "$GITHUB_ORG"
github_repo = "rust-knative-flux-template"
default_branch = "main"
image_registry = "$IMAGE_REGISTRY"
kafka_broker_url = "$KAFKA_DEV"
kafka_topic = "events"
kafka_bootstrap_servers_staging = "$KAFKA_STAGING"
kafka_bootstrap_servers_prod = "$KAFKA_PROD"
use_default_scaling = true
EOF

mkdir -p "$WORKDIR/generated"
cargo generate --path "$SNAP" --name df-test \
	--values-file "$WORKDIR/platform-values.toml" \
	--destination "$WORKDIR/generated" --silent --allow-commands \
	>"$WORKDIR/generate-platform.log" 2>&1 || {
	tail -40 "$WORKDIR/generate-platform.log" >&2
	die "platform generation failed"
}
PROJECT="$WORKDIR/generated/df-test"
[[ -d "$PROJECT" ]] || die "generated project missing"
CHART_DIR="$PROJECT/deploy/chart"
helm dependency build "$CHART_DIR" >"$WORKDIR/helm-deps.log" 2>&1 || {
	tail -30 "$WORKDIR/helm-deps.log" >&2
	die "helm dependency build failed"
}

# add <slug> <expected workload> <expected source mode> <lakehouse 0|1> <args...>
add_service() {
	local slug="$1"
	shift
	local log="$WORKDIR/add-$slug.log"
	if ! (cd "$PROJECT" && bash scripts/add-dataflow-service.sh --name "$slug" "$@") \
		>"$log" 2>&1; then
		tail -40 "$log" >&2
		fail "add-dataflow-service failed for $slug"
		return 1
	fi
	[[ -f "$PROJECT/services/$slug/.cargo-generate/values.toml" ]] ||
		fail "$slug snapshot written"
	grep -q '^subfolder = "dataflow-template"$' "$PROJECT/services/$slug/.cargo-generate/values.toml" ||
		fail "$slug snapshot records dataflow-template"
	local members
	members="$(grep -c "\"services/$slug\"" "$PROJECT/Cargo.toml" || true)"
	[[ "$members" == "1" ]] || fail "$slug workspace member appended once (got $members)"
	for env in dev staging prod; do
		local count
		count="$(grep -cF "services/$slug/deploy/overlays/$env" "$PROJECT/deploy/overlays/$env/kustomization.yaml" || true)"
		[[ "$count" == "1" ]] || fail "$slug $env overlay registered once (got $count)"
	done
	return 0
}

render_service() {
	local slug="$1"
	local render="$WORKDIR/renders/$slug"
	mkdir -p "$render"
	for env in dev staging prod; do
		mkdir -p "$render/$env"
		if ! kubectl kustomize "$PROJECT/services/$slug/deploy/overlays/$env" \
			>"$render/$env/overlay.yaml" 2>"$render/$env/kustomize.err"; then
			fail "$slug/$env kustomize render"
			return 1
		fi
		local ns
		ns="$(yq -r 'select(.kind == "HelmRelease") | .metadata.namespace' "$render/$env/overlay.yaml")"
		yq 'select(.kind == "HelmRelease") | .spec.values' "$render/$env/overlay.yaml" >"$render/$env/values.yaml"
		if ! helm template "$slug" "$CHART_DIR" -f "$render/$env/values.yaml" \
			--namespace "$ns" --kube-version 1.32.0 \
			>"$render/$env/chart.yaml" 2>"$render/$env/helm.err"; then
			tail -20 "$render/$env/helm.err" >&2
			fail "$slug/$env helm render"
			return 1
		fi
	done
	return 0
}

# verify <slug> <knative|deployment> <direct|knative-source> <lakehouse 0|1> <topic> <group> <workers> <min> <max>
verify() {
	local slug="$1" kind="$2" ingestion="$3" lake="$4" topic="$5" group="$6" workers="$7" min_scale="$8" max_scale="$9"
	local svc="$PROJECT/services/$slug"
	local render="$WORKDIR/renders/$slug"

	if grep -rInE '\{%|\{\{' "$svc" --exclude=values.toml >/dev/null 2>&1; then
		fail "$slug has unrendered Liquid"
	fi

	if [[ "$ingestion" == "direct" ]]; then
		[[ -f "$svc/src/consumer.rs" ]] || fail "$slug direct consumer source present"
		[[ ! -f "$svc/src/handlers/events.rs" ]] || fail "$slug source handler absent in direct mode"
		grep -q '^rdkafka' "$svc/Cargo.toml" || fail "$slug rdkafka dependency present"
	else
		[[ -f "$svc/src/handlers/events.rs" ]] || fail "$slug CloudEvent handler present"
		[[ ! -f "$svc/src/consumer.rs" ]] || fail "$slug direct consumer absent in source mode"
		grep -q '^axum-cloudevents' "$svc/Cargo.toml" || fail "$slug cloudevents dependency present"
	fi

	if [[ "$lake" == "1" ]]; then
		[[ -f "$svc/src/lakehouse.rs" ]] || fail "$slug lakehouse source present"
		[[ -f "$svc/src/handlers/query.rs" ]] || fail "$slug query handler present"
		grep -q 'datafusion = "=54.2.0"' "$svc/Cargo.toml" || fail "$slug pinned datafusion"
		grep -q 'iceberg = "=0.11.0"' "$svc/Cargo.toml" || fail "$slug pinned iceberg"
		grep -q 'rust-version = "1.95"' "$svc/Cargo.toml" || fail "$slug lakehouse MSRV 1.95"
	else
		[[ ! -e "$svc/src/lakehouse.rs" ]] || fail "$slug lakehouse source absent"
		[[ ! -e "$svc/src/handlers/query.rs" ]] || fail "$slug query handler absent"
		if grep -qE '^(datafusion|iceberg|opendal)' "$svc/Cargo.toml"; then
			fail "$slug lakehouse deps absent"
		fi
	fi

	python3 - "$slug" "$kind" "$ingestion" "$lake" "$topic" "$group" "$workers" "$min_scale" "$max_scale" \
		"$render" "$svc" <<'PY'
import os
import sys
import yaml

slug, kind, ingestion, lake, topic, group, workers, min_scale, max_scale, render, svc = sys.argv[1:]
lake = lake == "1"
failures = []

def check(label, cond, detail=""):
    if cond:
        print(f"PASS {slug} {label}")
    else:
        print(f"FAIL {slug} {label}" + (f": {detail}" if detail else ""), file=sys.stderr)
        failures.append(label)

def load(path):
    with open(path, encoding="utf-8") as fh:
        return [d for d in yaml.safe_load_all(fh) if isinstance(d, dict) and d]

def env_map(container):
    return {e.get("name"): e for e in (container.get("env") or []) if isinstance(e, dict)}

for env in ("dev", "staging", "prod"):
    overlay = load(os.path.join(render, env, "overlay.yaml"))
    chart = load(os.path.join(render, env, "chart.yaml"))
    text = open(os.path.join(render, env, "chart.yaml"), encoding="utf-8").read()
    releases = [d for d in overlay if d.get("kind") == "HelmRelease"]
    check(f"{env} HelmRelease present", len(releases) == 1, len(releases))
    if not releases:
        continue
    values = releases[0].get("spec", {}).get("values", {}) or {}
    check(f"{env} no objectBuckets", "objectBuckets" not in values)
    app = (values.get("services") or {}).get("app") or {}
    env_entries = env_map({"env": app.get("env")})
    for key in ("APP__KAFKA__TOPIC", "APP__KAFKA__CONSUMER_GROUP", "APP__TIMELY__WORKER_THREADS"):
        check(f"{env} {key}", key in env_entries, sorted(env_entries))
    check(f"{env} topic value", env_entries.get("APP__KAFKA__TOPIC", {}).get("value") == topic)
    check(f"{env} group value", env_entries.get("APP__KAFKA__CONSUMER_GROUP", {}).get("value") == group)
    check(f"{env} workers value", str(env_entries.get("APP__TIMELY__WORKER_THREADS", {}).get("value")) == workers)
    if lake:
        check(f"{env} lakehouse rest uri env", env_entries.get("APP__LAKEHOUSE__REST_URI", {}).get("value", "").startswith("http"))
        check(f"{env} lakehouse warehouse env", "APP__LAKEHOUSE__WAREHOUSE" in env_entries)
        check(f"{env} query disabled by default", env_entries.get("APP__LAKEHOUSE__QUERY_ENABLED", {}).get("value") == "false")
        check(f"{env} lakehouse reuses app-data claim", any(
            ((e.get("valueFrom") or {}).get("secretKeyRef") or {}).get("name") == "df-test-app-data"
            for e in env_entries.values()
        ))
    else:
        check(f"{env} no lakehouse env", not any(k.startswith("APP__LAKEHOUSE__") for k in env_entries))

    kafka_sources = [d for d in chart if d.get("kind") == "KafkaSource"]
    knative_services = [d for d in chart if d.get("kind") == "Service" and str(d.get("apiVersion", "")).startswith("serving.knative.dev/")]
    if kind == "knative":
        app_services = [d for d in knative_services if (d.get("metadata") or {}).get("name") == slug]
        expected_services = 2 if ingestion == "knative-source" else 1
        check(f"{env} Knative Service count", len(knative_services) == expected_services, len(knative_services))
        check(f"{env} app Knative Service present", len(app_services) == 1, len(app_services))
        check(f"{env} no Deployment", not any(d.get("kind") == "Deployment" for d in chart))
        if app_services:
            annotations = (((app_services[0].get("spec") or {}).get("template") or {}).get("metadata") or {}).get("annotations") or {}
            check(f"{env} min-scale", annotations.get("autoscaling.knative.dev/min-scale") == min_scale, annotations.get("autoscaling.knative.dev/min-scale"))
            check(f"{env} max-scale", annotations.get("autoscaling.knative.dev/max-scale") == max_scale, annotations.get("autoscaling.knative.dev/max-scale"))
        check(f"{env} min-scale >= 1", int(min_scale) >= 1)
        check(f"{env} KafkaSource presence", len(kafka_sources) == (1 if ingestion == "knative-source" else 0), len(kafka_sources))
    else:
        deployments = [d for d in chart if d.get("kind") == "Deployment"]
        check(f"{env} Deployment present", len(deployments) == 1, len(deployments))
        check(f"{env} no Knative Service", not knative_services)
        check(f"{env} no KafkaSource", not kafka_sources)
        check(f"{env} no autoscaling.knative.dev", "autoscaling.knative.dev" not in text)
        if deployments:
            check(f"{env} replicas set", (deployments[0].get("spec") or {}).get("replicas") == 1)

    check(f"{env} no CNPG/broker/catalog resources", not any(
        d.get("kind") in {"Cluster", "Pooler", "ScheduledBackup", "ObjectStore", "ObjectBucketClaim", "Redpanda", "Kafka", "Broker", "Trigger"}
        for d in overlay + chart
    ))
    check(f"{env} no Liquid", "{{" not in text and "{%" not in text)

sys.exit(1 if failures else 0)
PY
}

run_variant() {
	local name="$1" slug="$2" kind="$3" ingestion="$4" lake="$5" topic="$6" group="$7" workers="$8" min_scale="$9" max_scale="${10}"
	shift 10
	VARIANTS=$((VARIANTS + 1))
	if ! add_service "$slug" "$@"; then
		fail "variant $name generation"
		return
	fi
	if ! render_service "$slug"; then
		fail "variant $name render"
		return
	fi
	if ! verify "$slug" "$kind" "$ingestion" "$lake" "$topic" "$group" "$workers" "$min_scale" "$max_scale"; then
		fail "variant $name verification"
	fi
	pass "variant $name"
}

run_variant knative-direct stream-direct knative direct 0 \
	stream-direct-events stream-direct-consumers 1 1 1 \
	--workload knative --kafka-consumer direct

run_variant deployment-direct stream-deploy deployment direct 0 \
	stream-deploy-events stream-deploy-consumers 2 1 1 \
	--workload deployment --kafka-consumer direct --timely-workers 2

run_variant knative-source stream-source knative knative-source 0 \
	stream-source-events stream-source-consumers 1 1 1 \
	--workload knative --kafka-consumer knative-source

run_variant knative-lakehouse stream-lake knative direct 1 \
	stream-lake-events stream-lake-consumers 1 1 1 \
	--workload knative --lakehouse --gravitino-uri http://gravitino.default.svc:9001/iceberg/ \
	--lakehouse-warehouse s3://df-test-app-data/warehouse

# Direct and source modes are mutually exclusive / invalid combinations fail.
if (cd "$PROJECT" && bash scripts/add-dataflow-service.sh --name bad --kafka-consumer both \
	--dry-run ) >/dev/null 2>&1; then
	fail "invalid --kafka-consumer should fail"
else
	pass "invalid --kafka-consumer rejected"
fi
if (cd "$PROJECT" && bash scripts/add-dataflow-service.sh --name bad-deploy --workload deployment \
	--kafka-consumer knative-source --dry-run) >/dev/null 2>&1; then
	fail "deployment + knative-source should fail"
else
	pass "deployment + knative-source rejected"
fi
if (cd "$PROJECT" && bash scripts/add-dataflow-service.sh --name bad-scale --knative-min-scale 0 \
	--dry-run) >/dev/null 2>&1; then
	fail "knative-min-scale 0 should fail"
else
	pass "knative-min-scale 0 rejected"
fi

# Dry-run must leave the tree unchanged and not create the service directory.
before="$(cd "$PROJECT" && find . -type f -not -path './target/*' -print0 | sort -z | xargs -0 sha256sum | sha256sum)"
if ! (cd "$PROJECT" && bash scripts/add-dataflow-service.sh --name dry-check --dry-run) \
	>"$WORKDIR/dry-run.log" 2>&1; then
	fail "dry-run command"
fi
after="$(cd "$PROJECT" && find . -type f -not -path './target/*' -print0 | sort -z | xargs -0 sha256sum | sha256sum)"
[[ "$before" == "$after" ]] && pass "dry-run leaves tree unchanged" || fail "dry-run modified tree"
[[ ! -e "$PROJECT/services/dry-check" ]] && pass "dry-run creates no service dir" || fail "dry-run created service dir"

# Snapshot re-render round trip for one generated dataflow service.
RT="$WORKDIR/roundtrip"
mkdir -p "$RT"
if cargo generate --path "$TEMPLATE_PATH" --name stream-direct --init \
	--values-file "$PROJECT/services/stream-direct/.cargo-generate/values.toml" \
	--destination "$RT" --silent >"$WORKDIR/roundtrip.log" 2>&1; then
	if diff -r --exclude=.cargo-generate "$PROJECT/services/stream-direct" "$RT" >/dev/null; then
		pass "snapshot re-renders dataflow service"
	else
		fail "snapshot re-render differs"
	fi
else
	tail -30 "$WORKDIR/roundtrip.log" >&2
	fail "snapshot re-render command"
fi

# Compile generated variants (Knative + Deployment, direct + source).
if [[ "$RUN_CARGO_CHECK" == "1" ]]; then
	for pkg in stream_direct stream_deploy stream_source; do
		if (cd "$PROJECT" && cargo check -p "$pkg" >"$WORKDIR/check-$pkg.log" 2>&1); then
			pass "cargo check $pkg"
		else
			tail -60 "$WORKDIR/check-$pkg.log" >&2
			fail "cargo check $pkg"
		fi
	done
fi
if [[ "$CHECK_LAKEHOUSE" == "1" ]]; then
	if (cd "$PROJECT" && cargo check -p stream_lake >"$WORKDIR/check-stream_lake.log" 2>&1); then
		pass "cargo check stream_lake"
	else
		tail -80 "$WORKDIR/check-stream_lake.log" >&2
		fail "cargo check stream_lake"
	fi
fi

printf '\nTOTAL variants=%s pass=%s fail=%s\n' "$VARIANTS" "$PASS" "$FAIL"
if [[ "$FAIL" -ne 0 ]]; then
	exit 1
fi
printf 'PASS dataflow render matrix (%s variants)\n' "$VARIANTS"
