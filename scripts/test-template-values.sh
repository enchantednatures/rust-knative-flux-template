#!/usr/bin/env bash
#
# test-template-values.sh - end-to-end tests for the generation-inputs snapshot
# (`.cargo-generate/values.toml`) and `scripts/update-from-template.sh`.
#
# Covers:
#   1. generation records the snapshot and removes the `.gitkeep` placeholder;
#   2. re-generating from the snapshot reproduces the tree byte-for-byte;
#   3. `add-service` records a per-service snapshot that re-renders identically;
#   4. `update-from-template.sh` merges an upstream change, keeps local edits,
#      refreshes the snapshot, preserves the crate name (the `--name` input,
#      which is not the `project_name` answer), survives overlay registration
#      lines added by `add-service`, and reports genuine conflicts;
#   5. a service-only update reports "already up to date" when the service
#      template did not change.
#
# Usage:
#   bash scripts/test-template-values.sh
#
# Environment:
#   WORKDIR          Fixture directory (default: mktemp under /tmp)
#   KEEP_WORKDIR=1   Keep the fixture directory after the run
#   TEMPLATE_PATH    Template root under test (default: this repository)
#
# Requires: bash, git, cargo-generate >= 0.23.14, python3 (3.11+ for tomllib,
# or the `tomli` package), yq v4 (service part), rustfmt (the post-generation
# hook formats the generated project). Every invocation uses `--values-file`
# with TOML [values] files (see docs/GENERATION.md).

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname -- "$SCRIPT_DIR")"
TEMPLATE_PATH="${TEMPLATE_PATH:-$ROOT}"
KEEP_WORKDIR="${KEEP_WORKDIR:-0}"

PROJECT_INPUT="orders-api"
PROJECT_ANSWER="example-app"
LEAN_VALUES="$TEMPLATE_PATH/template-values.toml"

if [[ -z "${WORKDIR:-}" ]]; then
	WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/template-values.XXXXXX")"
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

pass() { echo "✓ $*"; }

section() {
	echo
	echo "── $* ──"
}

gitc() { # <repo> <git args...>
	local repo="$1"
	shift
	git -C "$repo" -c user.name="Template Values Test" \
		-c user.email="template-values@example.com" "$@"
}

require_tools() {
	command -v cargo >/dev/null 2>&1 || fail "cargo is required"
	bash "$SCRIPT_DIR/check-cargo-generate-version.sh" ||
		fail "cargo-generate is missing or does not meet the template minimum"
	command -v git >/dev/null 2>&1 || fail "git is required"
	command -v python3 >/dev/null 2>&1 || fail "python3 is required"
	command -v rustfmt >/dev/null 2>&1 || command -v cargo-fmt >/dev/null 2>&1 ||
		echo "⚠  rustfmt not found; generated files may stay unformatted" >&2
}

toml_get() { # <file> <section> <key>
	awk -v section="$2" -v key="$3" '
		/^[[:space:]]*\[/ {
			s = $0; sub(/^[[:space:]]*\[/, "", s); sub(/\][[:space:]]*$/, "", s); next
		}
		s == section {
			line = $0
			if (line ~ ("^[[:space:]]*" key "[[:space:]]*=")) {
				sub(/^[^=]*=[[:space:]]*/, "", line); sub(/[[:space:]]+$/, "", line)
				if (line ~ /^".*"$/) { line = substr(line, 2, length(line) - 2) }
				print line; exit
			}
		}
	' "$1"
}

copy_template() { # <dest>
	local dest="$1"
	mkdir -p "$dest"
	tar -C "$TEMPLATE_PATH" \
		--exclude='./.git' --exclude='./target' --exclude='./generated' \
		-cf - . | tar -C "$dest" -xf -
}

# ── 1. Generation records the snapshot ────────────────────────────────────

section "values preset validation"
require_tools

INVALID_VALUES="$WORKDIR/invalid-values.toml"
cp "$TEMPLATE_PATH/ci/template-values-full.toml" "$INVALID_VALUES"
grep -v '^kafka_consumer_group =' "$INVALID_VALUES" >"$INVALID_VALUES.tmp"
mv "$INVALID_VALUES.tmp" "$INVALID_VALUES"
if check_output="$(bash "$TEMPLATE_PATH/scripts/check-template-values.sh" \
	--values "$INVALID_VALUES" 2>&1)"; then
	fail "validator accepted a preset missing kafka_consumer_group"
fi
grep -q 'missing required placeholder' <<<"$check_output" ||
	fail "validator did not explain the missing value: $check_output"
grep -q 'kafka_consumer_group' <<<"$check_output" ||
	fail "validator did not name the missing key: $check_output"
pass "values preset validation names missing keys"

python3 - "$TEMPLATE_PATH" "$WORKDIR" <<'PY'
import pathlib
import subprocess
import sys

template = pathlib.Path(sys.argv[1])
workdir = pathlib.Path(sys.argv[2])
base = (template / "ci/template-values-full.toml").read_text(encoding="utf-8")
validator = template / "scripts/check-template-values.sh"


def reject(label: str, text: str, needle: str) -> None:
    path = workdir / f"invalid-{label}.toml"
    path.write_text(text, encoding="utf-8")
    result = subprocess.run(
        ["bash", str(validator), "--values", str(path)],
        capture_output=True,
        text=True,
    )
    if result.returncode == 0:
        raise SystemExit(f"validator accepted {label}")
    output = result.stdout + result.stderr
    if needle not in output:
        raise SystemExit(
            f"validator output for {label} missing {needle!r}: {output}"
        )


reject(
    "type",
    base.replace("use_default_scaling = false", 'use_default_scaling = "no"', 1),
    "must be a bool",
)
reject(
    "choice",
    base.replace('workload_type = "Knative"', 'workload_type = "CronJob"', 1),
    "is not one of",
)
reject(
    "unknown",
    base + 'unknown_placeholder = "x"\n',
    "unknown placeholder `unknown_placeholder`",
)
reject(
    "inactive-array",
    base + 'bucket_notification_events = ["put"]\n',
    "array placeholder `bucket_notification_events` is inactive",
)
PY
pass "values preset validation rejects type, choice, unknown, and inactive-array errors"

section "generation snapshot"
require_tools

TEMPLATE_SRC="$WORKDIR/template"
copy_template "$TEMPLATE_SRC"
[[ -f "$LEAN_VALUES" ]] || fail "missing lean values fixture: $LEAN_VALUES"

GEN_DIR="$WORKDIR/generated"
mkdir -p "$GEN_DIR"
if ! cargo generate --path "$TEMPLATE_SRC" \
	--name "$PROJECT_INPUT" \
	--values-file "$LEAN_VALUES" \
	--silent --allow-commands \
	--destination "$GEN_DIR" >"$WORKDIR/generate.log" 2>&1; then
	tail -40 "$WORKDIR/generate.log" >&2
	fail "generation failed (see $WORKDIR/generate.log)"
fi

PROJECT="$GEN_DIR/$PROJECT_INPUT"
SNAPSHOT="$PROJECT/.cargo-generate/values.toml"
[[ -d "$PROJECT" ]] || fail "generated project not found at $PROJECT"
[[ -f "$SNAPSHOT" ]] || fail "generation did not write .cargo-generate/values.toml"
[[ ! -e "$PROJECT/.cargo-generate/.gitkeep" ]] || fail ".gitkeep was not removed after writing the snapshot"

python3 - "$SNAPSHOT" <<'PY' || fail "snapshot is not valid TOML"
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    data = tomllib.load(fh)
assert "values" in data, "missing [values]"
assert "template" in data, "missing [template]"
assert data["values"]["project_name"], "missing project_name"
assert data["template"]["version"], "missing [template] version"
assert data["template"].get("name"), "missing [template] name"
PY

VERSION="$(toml_get "$SNAPSHOT" template version)"
[[ "$(toml_get "$SNAPSHOT" values project_name)" == "$PROJECT_ANSWER" ]] ||
	fail "project_name answer was not recorded"
[[ "$(toml_get "$SNAPSHOT" template name)" == "$PROJECT_INPUT" ]] ||
	fail "--name was not recorded in [template] name"
head -1 "$PROJECT/src/main.rs" | grep -q "use orders_api::" ||
	fail "crate name was not derived from --name"
pass "snapshot written with version $VERSION, name $PROJECT_INPUT"

# ── 2. Round trip ─────────────────────────────────────────────────────────

section "round trip from the snapshot"
ROUNDTRIP="$WORKDIR/roundtrip"
mkdir -p "$ROUNDTRIP"
if ! cargo generate --path "$TEMPLATE_SRC" \
	--name "$PROJECT_INPUT" \
	--values-file "$SNAPSHOT" \
	--silent --allow-commands \
	--destination "$ROUNDTRIP" >"$WORKDIR/roundtrip.log" 2>&1; then
	tail -40 "$WORKDIR/roundtrip.log" >&2
	fail "re-generation from the snapshot failed"
fi
diff -r --exclude=.git "$PROJECT" "$ROUNDTRIP/$PROJECT_INPUT" ||
	fail "re-generation from the snapshot is not byte-identical"
pass "snapshot reproduces the generated tree"

# ── 2b. Array placeholders round trip ─────────────────────────────────────

section "array placeholder round trip"
NOTIFY_VALUES="$WORKDIR/notify-values.toml"
cat >"$NOTIFY_VALUES" <<'TOML'
[values]
project_name = "notify-app"
project_author = "Template Values Test <test@example.com>"
generation_profile = "default"
workload_type = "Knative"
feature_s3 = true
feature_gravitino = false
feature_postgres = false
feature_kafka = true
event_source_kafka = true
feature_cron = false
feature_flagger = false
feature_gha_runner = false
feature_opencode_ci = false
feature_cluster_smoke = false
feature_grafana_dashboards = true
feature_keda = false
enable_image_updates = false
target_namespace = "default"
manage_namespace = true
github_org = "your-org"
github_repo = "your-repo"
default_branch = "main"
image_registry = "ghcr.io"
git_auth_secret = ""
image_pull_secret = ""
custom_domain = ""
network_policy_allow_all = false
use_default_scaling = true
kafka_managed_cluster = true
kafka_managed_provider = "redpanda"
feature_bucket_notifications = true
bucket_notification_events = ["put", "delete"]
bucket_notification_topic_prefix = ""
ceph_object_store_name = "ceph-objectstore"
ceph_object_store_namespace = "rook-ceph"
ceph_bucket_storage_class = "ceph-bucket"
kafka_topic = "events"
kafka_source_topic = ""
kafka_publish_topic = ""
kafka_consumer_group = "notify-app-consumers"
kafka_bootstrap_servers_staging = "kafka.staging.svc.cluster.local:9092"
kafka_bootstrap_servers_prod = "kafka.prod.svc.cluster.local:9092"
kafka_storage_class = "ceph-block"
TOML

NOTIFY_DIR="$WORKDIR/generated-notify"
mkdir -p "$NOTIFY_DIR"
if ! cargo generate --path "$TEMPLATE_SRC" \
	--name "notify-app" \
	--values-file "$NOTIFY_VALUES" \
	--silent --allow-commands \
	--destination "$NOTIFY_DIR" >"$WORKDIR/generate-notify.log" 2>&1; then
	tail -40 "$WORKDIR/generate-notify.log" >&2
	fail "generation with an array placeholder failed"
fi
NOTIFY_PROJECT="$NOTIFY_DIR/notify-app"
NOTIFY_SNAPSHOT="$NOTIFY_PROJECT/.cargo-generate/values.toml"
python3 - "$NOTIFY_SNAPSHOT" <<'PY' || fail "array placeholder is missing from the snapshot"
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    data = tomllib.load(fh)
events = data["values"].get("bucket_notification_events")
assert events == ["put", "delete"], f"bucket_notification_events = {events!r}"
PY
NOTIFY_ROUNDTRIP="$WORKDIR/roundtrip-notify"
mkdir -p "$NOTIFY_ROUNDTRIP"
if ! cargo generate --path "$TEMPLATE_SRC" \
	--name "notify-app" \
	--values-file "$NOTIFY_SNAPSHOT" \
	--silent --allow-commands \
	--destination "$NOTIFY_ROUNDTRIP" >"$WORKDIR/roundtrip-notify.log" 2>&1; then
	tail -40 "$WORKDIR/roundtrip-notify.log" >&2
	fail "re-generation with an array placeholder failed"
fi
diff -r --exclude=.git "$NOTIFY_PROJECT" "$NOTIFY_ROUNDTRIP/notify-app" ||
	fail "array placeholder round trip is not byte-identical"
pass "array placeholder is recorded and reproduces the generated tree"

# ── 3. Scratch template with an upstream change ───────────────────────────

section "update from a newer template"
SCRATCH="$WORKDIR/scratch"
copy_template "$SCRATCH"
gitc "$SCRATCH" init -q -b main
gitc "$SCRATCH" add -A
gitc "$SCRATCH" commit -qm "template $VERSION"
gitc "$SCRATCH" tag "v$VERSION"

# Upstream changes: a release bump (both the config and the hook constant, as
# the release checklist requires), a file the project will also edit
# (conflict), a different line of the same file it edits locally (clean merge),
# a file it keeps, and a service-template change.
IFS=. read -r _major _minor _patch <<<"$VERSION"
NEXT_VERSION="${_major}.${_minor}.$((_patch + 1))"
python3 - "$SCRATCH" "$VERSION" "$NEXT_VERSION" <<'PY'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
version = sys.argv[2]
next_version = sys.argv[3]

cfg = root / "cargo-generate.toml"
cfg.write_text(
    cfg.read_text().replace(f'version = "{version}"', f'version = "{next_version}"', 1)
)
service_cfg = root / "service-template/cargo-generate.toml"
service_cfg.write_text(
    service_cfg.read_text().replace(
        f'version = "{version}"', f'version = "{next_version}"', 1
    )
)
hook = root / "post-generate.rhai"
hook.write_text(
    hook.read_text().replace(
        f'const TEMPLATE_VALUES_VERSION = "{version}";',
        f'const TEMPLATE_VALUES_VERSION = "{next_version}";',
        1,
    )
)
main = root / "src/main.rs"
main.write_text(main.read_text().replace("use tokio::signal;", "use tokio::signal::unix;", 1))
faq = root / "docs/FAQ.md"
faq.write_text(faq.read_text() + "\n<!-- upstream doc tweak -->\n")
service_readme = root / "service-template/README.md.liquid"
service_readme.write_text(service_readme.read_text() + "\nUpstream service tweak.\n")
PY
gitc "$SCRATCH" add -A
gitc "$SCRATCH" commit -qm "template $NEXT_VERSION"
gitc "$SCRATCH" tag "v$NEXT_VERSION"

# Local changes in the generated project.
python3 - "$PROJECT" <<'PY'
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
main = root / "src/main.rs"
main.write_text(main.read_text().replace("use tokio::signal;", "use tokio::signal::ctrl_c;", 1))
faq = root / "docs/FAQ.md"
lines = faq.read_text().splitlines()
lines[0] = lines[0] + " (locally annotated)"
faq.write_text("\n".join(lines) + "\n")
arch = root / "docs/ARCHITECTURE.md"
arch.write_text(arch.read_text() + "\n<!-- local note -->\n")
PY

gitc "$PROJECT" init -q -b main 2>/dev/null || true
gitc "$PROJECT" add -A
gitc "$PROJECT" commit -qm "local changes"

# ── 4. Service snapshot (add-service) ─────────────────────────────────────

section "service snapshot"
if command -v yq >/dev/null 2>&1; then
	TEMPLATE_GIT_URL="$TEMPLATE_SRC" SERVICE_TEMPLATE_REF=main \
		bash "$PROJECT/scripts/add-service.sh" --name payments-api \
		--workload deployment --workload-strategy Recreate --disable-pdb \
		--enable-service-account \
		--service-account-resources configmaps,pods \
		--service-account-verbs get,list,watch \
		--replicas 3 \
		--service-account payments-runner \
		>"$WORKDIR/add-service.log" 2>&1 ||
		{
			tail -40 "$WORKDIR/add-service.log" >&2
			fail "add-service failed"
		}
	if grep -q "command not found" "$WORKDIR/add-service.log"; then
		tail -40 "$WORKDIR/add-service.log" >&2
		fail "add-service reported a missing command"
	fi
	grep -q "version:  $VERSION" "$WORKDIR/add-service.log" ||
		fail "add-service did not report the project template version"
	SERVICE="$PROJECT/services/payments-api"
	SERVICE_SNAPSHOT="$SERVICE/.cargo-generate/values.toml"
	[[ -f "$SERVICE_SNAPSHOT" ]] || fail "add-service did not write $SERVICE_SNAPSHOT"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" template name)" == "payments-api" ]] ||
		fail "service snapshot did not record [template] name"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" template version)" == "$VERSION" ]] ||
		fail "service snapshot did not record the template version"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" values workload_deployment)" == "true" ]] ||
		fail "service snapshot did not record workload_deployment=true"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" values workload_strategy_type)" == "Recreate" ]] ||
		fail "service snapshot did not record workload_strategy_type=Recreate"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" values workload_pdb_enabled)" == "false" ]] ||
		fail "service snapshot did not record workload_pdb_enabled=false"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" values replicas)" == "3" ]] ||
		fail "service snapshot did not record replicas"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" values pdb_enabled)" == "false" ]] ||
		fail "service snapshot did not record pdb_enabled"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" values service_account)" == "payments-runner" ]] ||
		fail "service snapshot did not record service_account"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" values enable_service_account)" == "true" ]] ||
		fail "service snapshot did not record enable_service_account"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" values service_account_cluster_wide)" == "false" ]] ||
		fail "service snapshot did not record service_account_cluster_wide"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" values service_account_resources)" == "configmaps,pods" ]] ||
		fail "service snapshot did not record service_account_resources"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" values service_account_verbs)" == "get,list,watch" ]] ||
		fail "service snapshot did not record service_account_verbs"
	[[ -f "$SERVICE/deploy/base/rbac.yaml" ]] ||
		fail "add-service did not generate the opt-in RBAC manifest"
	grep -q "kind: ServiceAccount" "$SERVICE/deploy/base/rbac.yaml" ||
		fail "generated RBAC manifest lacks ServiceAccount"
	[[ "$(yq -r '.spec.values.services.app.serviceAccountName // ""' "$SERVICE/deploy/base/helmrelease.yaml")" == "payments-runner" ]] ||
		fail "generated HelmRelease does not set the native serviceAccountName value"
	if yq -r '.spec.postRenderers // [] | .[].kustomize.patches[]?.patch // ""' "$SERVICE/deploy/base/helmrelease.yaml" 2>/dev/null |
		grep -q 'serviceAccountName'; then
		fail "generated HelmRelease still patches serviceAccountName via postRenderer"
	fi

	SERVICE_ROUNDTRIP="$WORKDIR/service-roundtrip"
	mkdir -p "$SERVICE_ROUNDTRIP"
	cargo generate --path "$TEMPLATE_SRC" service-template \
		--name payments-api --init \
		--values-file "$SERVICE_SNAPSHOT" \
		--silent --destination "$SERVICE_ROUNDTRIP" \
		>"$WORKDIR/service-roundtrip.log" 2>&1 ||
		{
			tail -40 "$WORKDIR/service-roundtrip.log" >&2
			fail "service re-generation from its snapshot failed"
		}
	diff -r --exclude=.git --exclude=.cargo-generate "$SERVICE" "$SERVICE_ROUNDTRIP" ||
		fail "service snapshot does not reproduce services/payments-api"
	pass "service snapshot written and reproducible"

	gitc "$PROJECT" add -A
	gitc "$PROJECT" commit -qm "add payments-api"
else
	echo "⚠  yq not found; skipping the service snapshot checks" >&2
fi

# ── 4b. Minimal profile add-service ───────────────────────────────────────

section "minimal profile add-service"
MINIMAL_VALUES="$TEMPLATE_PATH/template-values-minimal.toml"
if [[ -f "$MINIMAL_VALUES" ]] && command -v yq >/dev/null 2>&1; then
	MINIMAL_DIR="$WORKDIR/generated-minimal"
	mkdir -p "$MINIMAL_DIR"
	if ! cargo generate --path "$TEMPLATE_SRC" \
		--name "minimal-app" \
		--values-file "$MINIMAL_VALUES" \
		--silent --allow-commands \
		--destination "$MINIMAL_DIR" >"$WORKDIR/generate-minimal.log" 2>&1; then
		tail -40 "$WORKDIR/generate-minimal.log" >&2
		fail "minimal generation failed (see $WORKDIR/generate-minimal.log)"
	fi
	MINIMAL_PROJECT="$MINIMAL_DIR/minimal-app"
	if ! TEMPLATE_GIT_URL="$TEMPLATE_SRC" SERVICE_TEMPLATE_REF=main \
		bash "$MINIMAL_PROJECT/scripts/add-service.sh" --name orders-minimal \
		>"$WORKDIR/add-service-minimal.log" 2>&1; then
		tail -40 "$WORKDIR/add-service-minimal.log" >&2
		fail "add-service failed on a minimal-profile project"
	fi
	MINIMAL_SERVICE="$MINIMAL_PROJECT/services/orders-minimal"
	[[ -f "$MINIMAL_SERVICE/.cargo-generate/values.toml" ]] ||
		fail "minimal add-service did not write its snapshot"
	grep -q '^generation_profile = "minimal"$' \
		"$MINIMAL_SERVICE/.cargo-generate/values.toml" ||
		fail "minimal service snapshot did not inherit generation_profile"
	! grep -q 'utoipa' "$MINIMAL_SERVICE/Cargo.toml" ||
		fail "minimal service Cargo.toml still depends on utoipa"
	! grep -qE 'SwaggerUi|ApiDoc|/api/v1/hello' "$MINIMAL_SERVICE/src/routes.rs" ||
		fail "minimal service routes still include OpenAPI or /hello"
	[[ ! -e "$MINIMAL_SERVICE/src/handlers/api.rs" ]] ||
		fail "minimal service still ships src/handlers/api.rs"
	pass "add-service inherits the minimal profile and renders a minimal service"
else
	echo "⚠  yq or minimal preset missing; skipping minimal add-service check" >&2
fi

# ── 5. Preview + apply ────────────────────────────────────────────────────

section "update preview"
if ! bash "$PROJECT/scripts/update-from-template.sh" \
	--template "$SCRATCH" --root-only >"$WORKDIR/preview.log" 2>&1; then
	tail -40 "$WORKDIR/preview.log" >&2
	fail "preview failed"
fi
cat "$WORKDIR/preview.log"
grep -q "conflicts (marked in the files):" "$WORKDIR/preview.log" ||
	fail "preview did not report the expected conflict"
grep -q "src/main.rs" "$WORKDIR/preview.log" ||
	fail "preview did not name the conflicting file"
grep -q "preview only" "$WORKDIR/preview.log" ||
	fail "preview should not claim to have written anything"
[[ ! -e "$PROJECT/src/main.rs.orig" ]] || fail "preview wrote into the worktree"
gitc "$PROJECT" diff --quiet || fail "preview modified the worktree"
pass "preview is read-only and reports the conflict"

section "update apply"
if ! bash "$PROJECT/scripts/update-from-template.sh" \
	--template "$SCRATCH" --root-only --apply >"$WORKDIR/apply.log" 2>&1; then
	tail -40 "$WORKDIR/apply.log" >&2
	fail "apply failed"
fi
cat "$WORKDIR/apply.log"

grep -q "<<<<<<<" "$PROJECT/src/main.rs" || fail "apply did not leave conflict markers"
grep -q "locally annotated" "$PROJECT/docs/FAQ.md" || fail "apply lost the local FAQ edit"
grep -q "upstream doc tweak" "$PROJECT/docs/FAQ.md" || fail "apply lost the upstream FAQ edit"
grep -q "local note" "$PROJECT/docs/ARCHITECTURE.md" || fail "apply lost a local-only edit"
if grep -q "upstream doc tweak" "$PROJECT/docs/ARCHITECTURE.md"; then
	fail "apply copied an upstream change into a file the template never changed"
fi
head -1 "$PROJECT/src/main.rs" | grep -q "use orders_api::" ||
	fail "apply changed the crate name"
grep -q "services/payments-api/deploy/overlays/dev" "$PROJECT/deploy/overlays/dev/kustomization.yaml" ||
	fail "apply dropped the overlay registration added by add-service"
[[ "$(toml_get "$SNAPSHOT" template name)" == "$PROJECT_INPUT" ]] ||
	fail "apply changed [template] name"
[[ "$(toml_get "$SNAPSHOT" template version)" == "$NEXT_VERSION" ]] ||
	fail "apply did not advance the recorded template version"
pass "apply merged, preserved local work, and reported the conflict"

# ── 6. Service update ────────────────────────────────────────────────────

section "service update"
if [[ -d "$PROJECT/services/payments-api" ]]; then
	SERVICE="$PROJECT/services/payments-api"
	SERVICE_SNAPSHOT="$SERVICE/.cargo-generate/values.toml"

	# The service tree changed upstream, so the first update merges it.
	gitc "$PROJECT" add -A
	gitc "$PROJECT" commit -qm "apply root update"
	if ! bash "$PROJECT/scripts/update-from-template.sh" \
		--template "$SCRATCH" --service payments-api --apply >"$WORKDIR/service-apply.log" 2>&1; then
		tail -40 "$WORKDIR/service-apply.log" >&2
		fail "service update failed"
	fi
	cat "$WORKDIR/service-apply.log"
	grep -q "Upstream service tweak." "$SERVICE/README.md" ||
		fail "service update did not merge the upstream service-template change"
	grep -q "already up to date" "$WORKDIR/service-apply.log" &&
		fail "service update should not have been a no-op"
	[[ "$(toml_get "$SERVICE_SNAPSHOT" template version)" == "$NEXT_VERSION" ]] ||
		fail "service update did not advance the recorded template version"

	# With the base advanced to the new version the second run is a no-op.
	gitc "$PROJECT" add -A
	gitc "$PROJECT" commit -qm "apply service update"
	if ! bash "$PROJECT/scripts/update-from-template.sh" \
		--template "$SCRATCH" --service payments-api >"$WORKDIR/service-noop.log" 2>&1; then
		tail -40 "$WORKDIR/service-noop.log" >&2
		fail "second service update failed"
	fi
	cat "$WORKDIR/service-noop.log"
	grep -q "already up to date" "$WORKDIR/service-noop.log" ||
		fail "second service update should report 'already up to date'"
	pass "service updates merge upstream changes and advance the base"
fi

# ── 7. Missing generation values ─────────────────────────────────────────

section "missing generation value error"
MISSING_SCRATCH="$WORKDIR/scratch-missing"
cp -a "$SCRATCH" "$MISSING_SCRATCH"
python3 - "$MISSING_SCRATCH" <<'PY'
import pathlib
import sys

cfg = pathlib.Path(sys.argv[1]) / "cargo-generate.toml"
text = cfg.read_text(encoding="utf-8")
needle = "[placeholders]\n"
assert needle in text, "missing [placeholders] section"
cfg.write_text(
    text.replace(
        needle,
        needle
        + 'required_new_value = { prompt = "New required value", type = "string" }\n',
        1,
    ),
    encoding="utf-8",
)
PY
gitc "$MISSING_SCRATCH" add -A
gitc "$MISSING_SCRATCH" commit -qm "require a new generation value"
if bash "$PROJECT/scripts/update-from-template.sh" \
	--template "$MISSING_SCRATCH" --root-only \
	>"$WORKDIR/missing-values.log" 2>&1; then
	fail "update succeeded despite the missing required generation value"
fi
grep -q 'Missing value for placeholder `required_new_value`' \
	"$WORKDIR/missing-values.log" ||
	{
		cat "$WORKDIR/missing-values.log" >&2
		fail "missing-value error did not name required_new_value concisely"
	}
pass "missing generation values are reported by name"

echo
echo "✓ template values and update flow verified"
