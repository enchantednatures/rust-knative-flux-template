#!/usr/bin/env bash
#
# generate-from-preset.sh - generate a project from a committed preset.
#
# cargo-generate has no native preset/profile flag, so this thin wrapper maps a
# preset name to `--values-file presets/<name>.toml`, overrides the
# preset's placeholder `project_name` with the requested project name, and runs
# with `--silent --allow-commands` for non-interactive generation.
#
# Usage:
#   scripts/generate-from-preset.sh <preset> <project-name> [cargo-generate args...]
#   scripts/generate-from-preset.sh --list
#
# Examples:
#   scripts/generate-from-preset.sh minimal my-service
#   scripts/generate-from-preset.sh knative-kafka events-api
#   scripts/generate-from-preset.sh deployment-kafka worker-api --destination /tmp/out
#
# Template-only helper; it is not shipped to generated projects.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
PRESETS_DIR="$ROOT/presets"

usage() {
	cat >&2 <<'USAGE'
Usage: scripts/generate-from-preset.sh <preset> <project-name> [cargo-generate args...]
       scripts/generate-from-preset.sh --list

Presets:
  minimal           Knative service, no optional features
  knative-kafka     Knative service with Kafka publishing + event source
  deployment-kafka  Deployment with Kafka publishing (no Knative artifacts)

Examples:
  scripts/generate-from-preset.sh minimal my-service
  scripts/generate-from-preset.sh knative-kafka events-api
USAGE
}

list_presets() {
	for preset in "$PRESETS_DIR"/*.toml; do
		[[ -e "$preset" ]] || continue
		basename "$preset" .toml
	done
}

case "${1:-}" in
--help | -h)
	usage
	exit 0
	;;
--list)
	list_presets
	exit 0
	;;
"")
	usage
	exit 2
	;;
esac

PRESET_NAME="$1"
PROJECT_NAME="${2:-}"
if [[ -z "$PROJECT_NAME" ]]; then
	usage >&2
	exit 2
fi
shift 2

PRESET_FILE="$PRESETS_DIR/$PRESET_NAME.toml"
if [[ ! -f "$PRESET_FILE" ]]; then
	echo "error: unknown preset '$PRESET_NAME' (expected one of: $(list_presets | tr '\n' ' '))" >&2
	exit 2
fi

if ! command -v cargo >/dev/null 2>&1 || ! cargo generate --version >/dev/null 2>&1; then
	echo "error: cargo-generate is required (cargo install cargo-generate --locked)" >&2
	exit 1
fi

exec cargo generate \
	--path "$ROOT" \
	--name "$PROJECT_NAME" \
	--values-file "$PRESET_FILE" \
	--define "project_name=$PROJECT_NAME" \
	--silent \
	--allow-commands \
	"$@"
