#!/usr/bin/env bash
# Fail when Cargo reports unused dependencies in this project's manifests.
#
# Cargo's manifest lints (unused_dependencies, unused_workspace_dependencies,
# and the build/dev variants) report unused entries as warnings, so a plain
# `cargo check` succeeds while still printing them. This script captures the
# check output and promotes those warnings to a non-zero exit code so CI
# catches manifest drift.
#
# The script also runs a self-test against a temporary crate with a
# known-unused path dependency. If the active Cargo toolchain does not emit
# the lint, the self-test fails instead of letting the check pass silently.
#
# Usage:
#   scripts/check-manifest-warnings.sh [cargo-options...]
#
# Runs from the project root. Extra arguments are forwarded to `cargo check`
# (for example `--all-features`). Requires: bash, cargo.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
cd "$ROOT"

if [[ ! -f Cargo.toml ]]; then
	echo "error: no Cargo.toml at $ROOT (run from a generated project)" >&2
	exit 1
fi

unused_dependency_warnings() {
	grep -E '^warning: unused .*dependency `' "$1" || true
}

SELF_TEST_DIR="$(mktemp -d)"
LOG="$(mktemp)"
trap 'rm -rf "$SELF_TEST_DIR" "$LOG"' EXIT

run_self_test() {
	mkdir -p "$SELF_TEST_DIR/unused-dep/src" "$SELF_TEST_DIR/app/src"

	cat >"$SELF_TEST_DIR/unused-dep/Cargo.toml" <<'EOF'
[package]
name = "unused-test-dep"
version = "0.1.0"
edition = "2024"
EOF
	echo 'pub fn unused() {}' >"$SELF_TEST_DIR/unused-dep/src/lib.rs"

	cat >"$SELF_TEST_DIR/app/Cargo.toml" <<'EOF'
[package]
name = "unused-dep-check"
version = "0.1.0"
edition = "2024"

[dependencies]
unused-test-dep = { path = "../unused-dep" }
EOF
	echo 'fn main() {}' >"$SELF_TEST_DIR/app/src/main.rs"

	local self_log="$SELF_TEST_DIR/check.log"
	# Run from the project root with --manifest-path so rustup selects the
	# same pinned toolchain (rust-toolchain.toml) that checks this project.
	if ! CARGO_TERM_COLOR=never cargo check \
		--manifest-path "$SELF_TEST_DIR/app/Cargo.toml" \
		--workspace --all-targets >"$self_log" 2>&1; then
		echo "error: manifest lint self-test failed to compile the fixture" >&2
		cat "$self_log" >&2
		exit 1
	fi

	if [[ -z "$(unused_dependency_warnings "$self_log")" ]]; then
		echo "error: manifest lint self-test failed: Cargo did not report a known-unused dependency." >&2
		echo "error: the active Cargo toolchain cannot enforce unused-dependency checks." >&2
		cat "$self_log" >&2
		exit 1
	fi
}

run_self_test

echo "==> cargo check --workspace --all-targets $*"
if ! CARGO_TERM_COLOR=never cargo check --workspace --all-targets "$@" >"$LOG" 2>&1; then
	cat "$LOG"
	exit 1
fi
cat "$LOG"

WARNINGS="$(unused_dependency_warnings "$LOG")"
if [[ -n "$WARNINGS" ]]; then
	printf '%s\n' "$WARNINGS" >&2
	echo "error: Cargo reported unused manifest dependencies; remove or gate them" >&2
	exit 1
fi

echo "manifest warnings: OK"
