#!/usr/bin/env bash
#
# test-presets.sh - render every committed preset non-interactively and assert
# the generated feature surface.
#
# Covers:
#   1. the lean values file and every presets/*.toml generate with
#      `--silent --allow-commands` and no interactive input;
#   2. the generation-inputs snapshot records the preset values;
#   3. enabled features ship their expected files and disabled features do not;
#   4. Deployment presets contain no Knative-only resources (Flagger,
#      KafkaSource/Trigger/PingSource, DomainMapping, scheduled-work artifacts),
#      including a derived Deployment values file that turns those
#      incompatible flags on to prove suppression;
#   5. generated presets pass `cargo check --workspace`;
#   6. the thin wrapper resolves `--list`, maps a preset name to the values
#      file, rejects path traversal, and overrides project_name with the
#      requested project name.
#
# Usage:
#   bash scripts/test-presets.sh
#
# Environment:
#   WORKDIR          Fixture directory (default: mktemp under /tmp)
#   KEEP_WORKDIR=1   Keep the fixture directory after the run
#   TEMPLATE_PATH    Template root under test (default: this repository)
#
# Requires: bash, cargo-generate >= 0.23.14 (checked by the central preflight),
# python3 3.11+ (tomllib), rustfmt (for the hook).

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname -- "$SCRIPT_DIR")"
TEMPLATE_PATH="${TEMPLATE_PATH:-$ROOT}"
KEEP_WORKDIR="${KEEP_WORKDIR:-0}"

if [[ -z "${WORKDIR:-}" ]]; then
	WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/template-presets.XXXXXX")"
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
	echo "✗ $*" >&2
	exit 1
}

require_tools() {
	command -v cargo >/dev/null 2>&1 || fail "cargo is required"
	bash "$TEMPLATE_PATH/scripts/check-cargo-generate-version.sh" >/dev/null ||
		fail "cargo-generate is missing or below the required minimum"
	command -v python3 >/dev/null 2>&1 || fail "python3 is required"
	command -v rustfmt >/dev/null 2>&1 || command -v cargo-fmt >/dev/null 2>&1 ||
		echo "⚠  rustfmt not found; generated files may stay unformatted" >&2
}

copy_template() { # <dest>
	local dest="$1"
	mkdir -p "$dest"
	tar -C "$TEMPLATE_PATH" \
		--exclude='./.git' --exclude='./target' --exclude='./generated' \
		-cf - . | tar -C "$dest" -xf -
}

assert_preset_output() { # <generated-dir> <values-file> <cargo-generate.toml>
	python3 - "$1" "$2" "$3" <<'PY'
import pathlib
import re
import sys
import tomllib

root = pathlib.Path(sys.argv[1])
preset_path = pathlib.Path(sys.argv[2])
cfg = tomllib.loads(pathlib.Path(sys.argv[3]).read_text(encoding="utf-8"))
configured = set(cfg.get("placeholders", {}))
for block in (cfg.get("conditional") or {}).values():
    if isinstance(block, dict) and isinstance(block.get("placeholders"), dict):
        configured.update(block["placeholders"])
values = tomllib.load(preset_path.open("rb"))["values"]
problems: list[str] = []


def flag(name: str) -> bool:
    return bool(values.get(name, False))


def check_path(rel: str, expected: bool, reason: str) -> None:
    actual = (root / rel).exists()
    if actual != expected:
        state = "present" if actual else "absent"
        problems.append(f"{rel} is {state}; expected {'present' if expected else 'absent'} ({reason})")


def check_text(rel: str, pattern: str, expected: bool, reason: str) -> None:
    text = (root / rel).read_text(encoding="utf-8")
    found = re.search(pattern, text, re.MULTILINE) is not None
    if found != expected:
        state = "matched" if found else "did not match"
        problems.append(f"{rel} {state} {pattern!r}; expected {'match' if expected else 'no match'} ({reason})")


workload = values.get("workload_type", "Knative")
deployment = workload == "Deployment"

# Common project surface.
for rel in (
    "Cargo.toml",
    "src/main.rs",
    "README.md",
    "deploy/base/helmrelease.yaml",
    ".cargo-generate/values.toml",
):
    check_path(rel, True, "core generated file")

# Template-only artifacts must not leak.
for rel in (
    "presets",
    "template-values.toml",
    "ci",
    "AGENTS.md",
    "CONTRIBUTING.md",
    "scripts/check-template-values.sh",
    "scripts/test-template-values.sh",
    "scripts/test-presets.sh",
    "scripts/generate-from-preset.sh",
    "scripts/generate-project.sh",
    "scripts/test-service-renders.sh",
    ".github/workflows/template-generate-and-validate.yaml",
):
    check_path(rel, False, "template-only artifact")

# The snapshot records the preset values.
try:
    snapshot = tomllib.load((root / ".cargo-generate/values.toml").open("rb"))
    snapshot_values = snapshot.get("values", {})
    if snapshot.get("template", {}).get("name") != values.get("project_name"):
        problems.append("snapshot [template] name does not match project_name")
    for name, expected in values.items():
        # Reserved placeholders from in-flight generation work are ignored by
        # older cargo-generate releases until the placeholder is declared.
        if name not in configured:
            continue
        actual = snapshot_values.get(name)
        if actual != expected:
            problems.append(
                f"snapshot value {name!r} = {actual!r}; expected {expected!r}"
            )
except Exception as exc:
    problems.append(f"could not read generated snapshot: {exc}")

helm = "deploy/base/helmrelease.yaml"

# Workload mode.
if deployment:
    for rel in (
        "src/handlers/stream.rs",
        "tests/stream_test.rs",
        "docs/LONG_RUNNING_WORKLOADS.md",
    ):
        check_path(rel, True, "Deployment workload file")
    check_text(helm, r"^\s+type:\s+Deployment\s*$", True, "Deployment rendered in HelmRelease")
    check_text(helm, r"^\s+scaling:\s*$", False, "Knative scaling block absent for Deployment")
    # Knative-only resources must not appear in Deployment output.
    for rel in (
        "deploy/components/flagger",
        "deploy/infrastructure/flagger",
        "deploy/flux/flagger-kustomization.yaml",
        "docs/FLAGGER.md",
        "docs/SCHEDULED_WORK.md",
        "scripts/dev/install-knative-eventing.sh",
        "docs/KAFKA_EVENTING.md",
        "scripts/dev/install-knative-kafka.sh",
        "deploy/overlays/dev/domain-mapping.yaml",
        "deploy/kyverno",
        "deploy/components/strimzi-metrics",
    ):
        check_path(rel, False, "Knative-only resource suppressed for Deployment")
    check_text(helm, r"^\s+pingsources:\s*$", False, "PingSource suppressed for Deployment")
    check_text(helm, r"^    kafka:\s*$", False, "KafkaSource/Broker suppressed for Deployment")
else:
    for rel in (
        "src/handlers/stream.rs",
        "tests/stream_test.rs",
        "docs/LONG_RUNNING_WORKLOADS.md",
    ):
        check_path(rel, False, "Knative workload omits Deployment-only file")
    check_text(helm, r"^\s+type:\s+Deployment\s*$", False, "Knative Service is not a Deployment")
    check_text(helm, r"^\s+scaling:\s*$", True, "Knative scaling block rendered")

# Optional feature surface.
if flag("feature_s3"):
    for rel in ("src/handlers/storage.rs", "tests/storage_test.rs", "docs/STORAGE.md"):
        check_path(rel, True, "feature_s3=true")
    check_text(helm, r"APP__S3__ENDPOINT", True, "feature_s3=true")
else:
    for rel in ("src/handlers/storage.rs", "tests/storage_test.rs", "docs/STORAGE.md"):
        check_path(rel, False, "feature_s3=false")
    check_text(helm, r"APP__S3__ENDPOINT", False, "feature_s3=false")

if flag("feature_postgres"):
    for rel in (
        "deploy/components/postgres",
        "src/handlers/items.rs",
        "build.rs",
        "migrations",
        "docs/POSTGRES.md",
    ):
        check_path(rel, True, "feature_postgres=true")
    check_path(
        "deploy/components/postgres-pooler",
        bool(values.get("postgres_pooler", True)),
        "postgres_pooler value",
    )
else:
    for rel in (
        "deploy/components/postgres",
        "deploy/components/postgres-pooler",
        "src/handlers/items.rs",
        "build.rs",
        "migrations",
        "docs/POSTGRES.md",
    ):
        check_path(rel, False, "feature_postgres=false")

if flag("feature_kafka"):
    for rel in (
        "src/handlers/kafka.rs",
        "tests/integration/kafka_publishing_test.rs",
        "docs/KAFKA_PUBLISHING.md",
    ):
        check_path(rel, True, "feature_kafka=true")
    check_text("config/default.toml", r"^\[kafka\]$", True, "feature_kafka=true")
    if "kafka_broker_url" in values:
        check_text(
            "config/default.toml",
            re.escape(values["kafka_broker_url"]),
            True,
            "Kafka broker URL rendered from preset",
        )
else:
    for rel in (
        "src/handlers/kafka.rs",
        "tests/integration/kafka_publishing_test.rs",
        "docs/KAFKA_PUBLISHING.md",
    ):
        check_path(rel, False, "feature_kafka=false")
    check_text("config/default.toml", r"^\[kafka\]$", False, "feature_kafka=false")

effective_event_source = flag("event_source_kafka") and not deployment
if effective_event_source:
    for rel in (
        "docs/KAFKA_EVENTING.md",
        "deploy/dev/infrastructure/kafka.yaml",
        "scripts/dev/install-knative-kafka.sh",
    ):
        check_path(rel, True, "Knative Kafka event source")
    check_text(helm, r"^    kafka:\s*$", True, "KafkaSource/Broker values rendered")
    if flag("kafka_managed_cluster"):
        check_text(helm, r"^\s+cluster:\s*$", True, "managed Kafka cluster rendered")
        check_text(helm, r"^\s+broker:\s*$", True, "managed Kafka Broker rendered")
    else:
        check_text(helm, r"bootstrapServers:", True, "external Kafka bootstrap rendered")
else:
    for rel in (
        "docs/KAFKA_EVENTING.md",
        "scripts/dev/install-knative-kafka.sh",
    ):
        check_path(rel, False, "no Knative Kafka event source")
    if not flag("event_source_kafka"):
        check_path("deploy/dev/infrastructure/kafka.yaml", False, "no local Kafka fixture")
    check_text(helm, r"^    kafka:\s*$", False, "no KafkaSource/Broker values")

flagger_active = flag("feature_flagger") and not deployment
for rel in (
    "deploy/components/flagger",
    "deploy/infrastructure/flagger",
    "deploy/flux/flagger-kustomization.yaml",
    "docs/FLAGGER.md",
):
    check_path(rel, flagger_active, "feature_flagger gated on Knative workload")

keda_active = flag("feature_keda") and flag("event_source_kafka") and not deployment
for rel in (
    "deploy/infrastructure/keda",
    "deploy/flux/keda-kustomization.yaml",
    "scripts/dev/install-keda.sh",
    "docs/KEDA_AUTOSCALING.md",
):
    check_path(rel, keda_active, "feature_keda gated on Knative Kafka event source")

cron_active = flag("feature_cron") and not deployment
check_text(helm, r"^\s+pingsources:\s*$", cron_active, "feature_cron gated on Knative workload")
for rel in ("docs/SCHEDULED_WORK.md", "scripts/dev/install-knative-eventing.sh"):
    check_path(rel, cron_active, "feature_cron gated on Knative workload")

check_path("deploy/infrastructure/gha-runner", flag("feature_gha_runner"), "feature_gha_runner")
check_path("docs/SELF_HOSTED_RUNNERS.md", flag("feature_gha_runner"), "feature_gha_runner")
check_path(".github/workflows/opencode.yaml", flag("feature_opencode_ci"), "feature_opencode_ci")
check_path("docs/OPENCODE_CI.md", flag("feature_opencode_ci"), "feature_opencode_ci")
check_path(
    "deploy/components/grafana-dashboards",
    flag("feature_grafana_dashboards"),
    "feature_grafana_dashboards",
)
check_path(
    "docs/GRAFANA_DASHBOARDS.md",
    flag("feature_grafana_dashboards"),
    "feature_grafana_dashboards",
)
check_path(
    ".github/workflows/smoke-deploy.yaml",
    flag("feature_cluster_smoke"),
    "feature_cluster_smoke",
)
for rel in (
    "deploy/flux/image-policy.yaml",
    "deploy/flux/image-update-automation.yaml",
    "deploy/flux/image-repository.yaml",
):
    check_path(rel, flag("enable_image_updates"), "enable_image_updates")

if problems:
    for problem in problems:
        print(f"✗ {problem}", file=sys.stderr)
    sys.exit(1)
print(f"✓ {preset_path.name}: generated '{values.get('project_name')}' ({workload}) matches preset")
PY
}

require_tools

TEMPLATE_SRC="$WORKDIR/template"
copy_template "$TEMPLATE_SRC"

PRESETS=("$TEMPLATE_SRC/template-values.toml" "$TEMPLATE_SRC"/presets/*.toml)
[[ -e "${PRESETS[1]:-}" ]] || fail "no presets found in presets/"

render_and_check() { # <name> <values-file> <dest>
	local preset_name="$1"
	local preset="$2"
	local dest="$3"
	local project_name
	project_name="$(python3 - "$preset" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    print(tomllib.load(fh)["values"]["project_name"])
PY
)"
	mkdir -p "$dest"
	echo "── Rendering preset: $preset_name ──"
	if ! bash "$TEMPLATE_SRC/scripts/generate-project.sh" --path "$TEMPLATE_SRC" \
		--name "$project_name" \
		--values-file "$preset" \
		--destination "$dest" \
		--silent --allow-commands >"$WORKDIR/$preset_name.log" 2>&1; then
		tail -40 "$WORKDIR/$preset_name.log" >&2
		fail "preset '$preset_name' failed to generate non-interactively"
	fi
	local generated="$dest/$project_name"
	[[ -d "$generated" ]] || fail "preset '$preset_name' did not create $generated"
	assert_preset_output "$generated" "$preset" "$TEMPLATE_SRC/cargo-generate.toml"
	if ! (cd "$generated" && cargo fmt --all -- --check) >"$WORKDIR/$preset_name-fmt.log" 2>&1; then
		tail -40 "$WORKDIR/$preset_name-fmt.log" >&2
		fail "preset '$preset_name' generated code that is not rustfmt-clean"
	fi
	if [[ "${SKIP_CARGO_CHECK:-0}" != "1" ]]; then
		if ! (cd "$generated" && cargo check --workspace --quiet) >"$WORKDIR/$preset_name-check.log" 2>&1; then
			tail -60 "$WORKDIR/$preset_name-check.log" >&2
			fail "preset '$preset_name' generated code that does not cargo check"
		fi
	fi
}

for preset in "${PRESETS[@]}"; do
	if [[ "$preset" == "$TEMPLATE_SRC/template-values.toml" ]]; then
		preset_name="lean"
	else
		preset_name="$(basename "$preset" .toml)"
	fi
	render_and_check "$preset_name" "$preset" "$WORKDIR/$preset_name"
done

# Prove Deployment suppression is not trivially satisfied by false flags: derive
# a Deployment values file that turns the Knative-only features on.
echo "── Forced incompatible flags on Deployment ──"
FORCED_VALUES="$WORKDIR/forced-deployment.toml"
python3 - "$TEMPLATE_SRC/presets/deployment-kafka.toml" "$FORCED_VALUES" <<'PY'
import sys, tomllib
src, dest = sys.argv[1], sys.argv[2]
with open(src, "rb") as fh:
    data = tomllib.load(fh)
values = data["values"]
values.update({
    "feature_flagger": True,
    "feature_keda": True,
    "event_source_kafka": True,
    "feature_cron": True,
    # feature_keda is ignored for Deployment (workload_type == Deployment), so
    # its conditional scale prompts stay inactive and are not required here.
    "canary_success_rate_threshold": "99",
    "canary_latency_threshold_ms": "500",
    "flagger_prometheus_url_staging": "http://prometheus.staging.svc.cluster.local:9090",
    "flagger_prometheus_url_prod": "http://prometheus.prod.svc.cluster.local:9090",
    "flagger_operator_metrics_server": "http://prometheus.observability.svc.cluster.local:9090",
    "flagger_load_tester_namespace": "flagger-system",
    "flagger_load_tester_service_name": "k6-loadtester",
    "flagger_load_tester_scheme": "http",
    "flagger_load_tester_port": "80",
    "flagger_load_tester_path": "/launch-test",
    "flagger_load_test_smoke_path": "/health/live",
    "flagger_load_test_path": "/health/live",
    "flagger_load_test_smoke_timeout": "1m",
    "flagger_load_test_timeout": "5m",
    "kafka_source_topic": "",
    "kafka_publish_topic": "",
    "kafka_consumer_group": "example-app-consumers",
    "kafka_bootstrap_servers_staging": "kafka.staging.svc.cluster.local:9092",
    "kafka_bootstrap_servers_prod": "kafka.prod.svc.cluster.local:9092",
    "kafka_managed_cluster": False,
    "kafka_managed_provider": "redpanda",
    "cron_schedule": "0 * * * *",
    "cron_timezone": "UTC",
    "cron_payload": '{"message":"scheduled tick"}',
})
lines = ["[values]"]
for key, value in values.items():
    if isinstance(value, bool):
        lines.append(f"{key} = {'true' if value else 'false'}")
    else:
        escaped = str(value).replace("\\", "\\\\").replace('"', '\\"')
        lines.append(f'{key} = "{escaped}"')
with open(dest, "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")
PY
if ! bash "$TEMPLATE_SRC/scripts/check-template-values.sh" --values "$FORCED_VALUES" >"$WORKDIR/forced-validate.log" 2>&1; then
	cat "$WORKDIR/forced-validate.log" >&2
	fail "derived forced-Deployment values file failed validation"
fi
render_and_check "deployment-kafka-forced" "$FORCED_VALUES" "$WORKDIR/deployment-kafka-forced"

# Exercise the thin wrapper: list presets and generate one with project_name
# overridden by the positional project-name argument.
echo "── Wrapper smoke test ──"
LIST_OUTPUT="$("$TEMPLATE_SRC/scripts/generate-from-preset.sh" --list)"
for expected in lean knative-kafka deployment-kafka; do
	grep -qx "$expected" <<<"$LIST_OUTPUT" || fail "wrapper --list is missing '$expected'"
done
if "$TEMPLATE_SRC/scripts/generate-from-preset.sh" ../ci/template-values-full traversal \
	--destination "$WORKDIR/traversal" >"$WORKDIR/traversal.log" 2>&1; then
	fail "wrapper accepted a path-traversal preset name"
fi
grep -q 'invalid preset name' "$WORKDIR/traversal.log" ||
	fail "wrapper did not explain the invalid preset name"
WRAPPER_DEST="$WORKDIR/wrapper"
mkdir -p "$WRAPPER_DEST"
if ! "$TEMPLATE_SRC/scripts/generate-from-preset.sh" lean wrapper-service \
	--destination "$WRAPPER_DEST" >"$WORKDIR/wrapper.log" 2>&1; then
	tail -40 "$WORKDIR/wrapper.log" >&2
	fail "generate-from-preset.sh failed for lean"
fi
[[ -d "$WRAPPER_DEST/wrapper-service" ]] || fail "wrapper did not create wrapper-service"
python3 - "$WRAPPER_DEST/wrapper-service/.cargo-generate/values.toml" <<'PY' || fail "wrapper did not override project_name"
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    data = tomllib.load(fh)
assert data["values"]["project_name"] == "wrapper-service", data["values"].get("project_name")
assert data["template"]["name"] == "wrapper-service", data["template"].get("name")
PY
echo "✓ wrapper maps preset names and overrides project_name"

echo
echo "✓ lean values file and all presets render, cargo check, and match their feature surface"
