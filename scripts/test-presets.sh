#!/usr/bin/env bash
#
# test-presets.sh - render every committed preset non-interactively and assert
# the generated feature surface.
#
# Covers:
#   1. every presets/*.toml generates with `--silent --allow-commands` and no
#      interactive input;
#   2. the generation-inputs snapshot records the preset values;
#   3. enabled features ship their expected files and disabled features do not;
#   4. Deployment presets contain no Knative-only resources (Flagger,
#      KafkaSource/Trigger/PingSource, DomainMapping, scheduled-work artifacts);
#   5. the thin wrapper resolves `--list`, maps a preset name to the values
#      file, and overrides project_name with the requested project name.
#
# Usage:
#   bash scripts/test-presets.sh
#
# Environment:
#   WORKDIR          Fixture directory (default: mktemp under /tmp)
#   KEEP_WORKDIR=1   Keep the fixture directory after the run
#   TEMPLATE_PATH    Template root under test (default: this repository)
#
# Requires: bash, cargo-generate >= 0.23, python3, rustfmt (for the hook).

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
	cargo generate --version >/dev/null 2>&1 || fail "cargo-generate is required"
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

assert_preset_output() { # <generated-dir> <preset-file>
	python3 - "$1" "$2" <<'PY'
import pathlib
import re
import sys
import tomllib

root = pathlib.Path(sys.argv[1])
preset_path = pathlib.Path(sys.argv[2])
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

PRESETS=("$TEMPLATE_SRC"/presets/*.toml)
[[ -e "${PRESETS[0]}" ]] || fail "no presets found in presets/"

for preset in "${PRESETS[@]}"; do
	preset_name="$(basename "$preset" .toml)"
	project_name="$(python3 - "$preset" <<'PY'
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    print(tomllib.load(fh)["values"]["project_name"])
PY
)"
	dest="$WORKDIR/$preset_name"
	mkdir -p "$dest"
	echo "── Rendering preset: $preset_name ──"
	if ! cargo generate --path "$TEMPLATE_SRC" \
		--name "$project_name" \
		--values-file "$preset" \
		--destination "$dest" \
		--silent --allow-commands >"$WORKDIR/$preset_name.log" 2>&1; then
		tail -40 "$WORKDIR/$preset_name.log" >&2
		fail "preset '$preset_name' failed to generate non-interactively"
	fi
	generated="$dest/$project_name"
	[[ -d "$generated" ]] || fail "preset '$preset_name' did not create $generated"
	assert_preset_output "$generated" "$preset"
	if ! (cd "$generated" && cargo fmt --all -- --check) >"$WORKDIR/$preset_name-fmt.log" 2>&1; then
		tail -40 "$WORKDIR/$preset_name-fmt.log" >&2
		fail "preset '$preset_name' generated code that is not rustfmt-clean"
	fi
done

# Exercise the thin wrapper: list presets and generate one with project_name
# overridden by the positional project-name argument.
echo "── Wrapper smoke test ──"
LIST_OUTPUT="$("$TEMPLATE_SRC/scripts/generate-from-preset.sh" --list)"
for expected in minimal knative-kafka deployment-kafka; do
	grep -qx "$expected" <<<"$LIST_OUTPUT" || fail "wrapper --list is missing '$expected'"
done
WRAPPER_DEST="$WORKDIR/wrapper"
mkdir -p "$WRAPPER_DEST"
if ! "$TEMPLATE_SRC/scripts/generate-from-preset.sh" minimal wrapper-service \
	--destination "$WRAPPER_DEST" >"$WORKDIR/wrapper.log" 2>&1; then
	tail -40 "$WORKDIR/wrapper.log" >&2
	fail "generate-from-preset.sh failed for minimal"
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
echo "✓ all ${#PRESETS[@]} presets render and match their feature surface"
