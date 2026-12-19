#!/usr/bin/env bash
#
# generate-project.sh - preflight cargo-generate, then generate from this
# template.
#
# Usage:
#   scripts/generate-project.sh [cargo generate arguments...]
#
# Example:
#   scripts/generate-project.sh --path . --name scratch \
#     --template-values-file ci/template-values-full.toml --allow-commands

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
	sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
	exit 0
fi

bash "$SCRIPT_DIR/check-cargo-generate-version.sh"
exec cargo generate "$@"
