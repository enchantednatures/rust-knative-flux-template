#!/usr/bin/env bash
# Fail when Cargo reports unused dependencies in this project's manifests.
#
# Cargo's manifest lints (unused_dependencies, unused_workspace_dependencies,
# and the build/dev variants) default to warn, so `cargo check` succeeds while
# still printing warnings. This script captures the check output and promotes
# those manifest warnings to a non-zero exit code so CI catches drift.
#
# Usage:
#   scripts/check-manifest-warnings.sh [cargo-options...]
#
# Runs from the project root. Extra arguments are forwarded to `cargo check`.
# Requires: bash, cargo.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
cd "$ROOT"

if [[ ! -f Cargo.toml ]]; then
	echo "error: no Cargo.toml at $ROOT (run from a generated project)" >&2
	exit 1
fi

LOG="$(mktemp)"
trap 'rm -f "$LOG"' EXIT

echo "==> cargo check --workspace --all-targets $*"
if ! CARGO_TERM_COLOR=never cargo check --workspace --all-targets "$@" >"$LOG" 2>&1; then
	cat "$LOG"
	exit 1
fi
cat "$LOG"

if grep -Eq '^warning: unused (workspace |build |dev )?dependency|^warning: .*\(manifest\) generated [0-9]+ warning' "$LOG"; then
	echo "error: Cargo reported unused manifest dependencies; remove or gate them" >&2
	exit 1
fi

echo "manifest warnings: OK"
