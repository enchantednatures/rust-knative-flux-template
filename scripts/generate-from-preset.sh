#!/usr/bin/env bash
#
# generate-from-preset.sh - generate a project from a committed preset.
#
# cargo-generate has no native preset/profile flag, so this thin wrapper maps a
# preset name to its values file, overrides the preset's `project_name` with
# the requested project name, and runs through the central cargo-generate
# preflight (`scripts/generate-project.sh`) with `--silent --allow-commands`.
#
# `lean` maps to the root `template-values.toml` (default generation profile,
# no optional infrastructure features); other presets live in `presets/`.
#
# Usage:
#   scripts/generate-from-preset.sh <preset> <project-name> [cargo-generate args...]
#   scripts/generate-from-preset.sh --list
#
# Examples:
#   scripts/generate-from-preset.sh lean my-service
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
  lean              Knative service, default profile, no optional features
  knative-kafka     Knative service with Kafka publishing + event source
  deployment-kafka  Deployment with Kafka publishing (no Knative artifacts)

Examples:
  scripts/generate-from-preset.sh lean my-service
  scripts/generate-from-preset.sh knative-kafka events-api
USAGE
}

list_presets() {
	echo "lean"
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

# Restrict preset names to a plain filename component so `<preset>` cannot
# escape presets/ (for example ../ci/template-values-full).
if [[ ! "$PRESET_NAME" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
	echo "error: invalid preset name '$PRESET_NAME' (use lowercase letters, digits, and hyphens)" >&2
	exit 2
fi

if [[ "$PRESET_NAME" == "lean" ]]; then
	PRESET_FILE="$ROOT/template-values.toml"
else
	PRESET_FILE="$PRESETS_DIR/$PRESET_NAME.toml"
fi
if [[ ! -f "$PRESET_FILE" ]]; then
	echo "error: unknown preset '$PRESET_NAME' (expected one of: $(list_presets | tr '\n' ' '))" >&2
	exit 2
fi

exec bash "$SCRIPT_DIR/generate-project.sh" \
	--path "$ROOT" \
	--name "$PROJECT_NAME" \
	--values-file "$PRESET_FILE" \
	--define "project_name=$PROJECT_NAME" \
	--silent \
	--allow-commands \
	"$@"
