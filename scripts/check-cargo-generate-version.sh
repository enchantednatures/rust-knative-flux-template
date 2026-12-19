#!/usr/bin/env bash
#
# check-cargo-generate-version.sh - preflight for cargo-generate.
#
# Verifies that `cargo generate` is on PATH and meets the template minimum from
# scripts/cargo-generate-version.sh. Fails fast with the bootstrap command when
# the CLI is missing or too old.
#
# Usage:
#   scripts/check-cargo-generate-version.sh
#
# Exit status: 0 when cargo-generate meets the minimum, 1 otherwise.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
VERSION_FILE="$SCRIPT_DIR/cargo-generate-version.sh"

if [[ ! -f "$VERSION_FILE" ]]; then
	echo "✗ $VERSION_FILE not found; re-merge the template update to restore the tooling scripts." >&2
	exit 1
fi

# shellcheck source=scripts/cargo-generate-version.sh
source "$VERSION_FILE"

bootstrap_hint() {
	echo "  Bootstrap the pinned version with: scripts/install-cargo-generate.sh" >&2
	echo "  (or: make bootstrap-cargo-generate in a generated project)" >&2
}

parse_version() {
	local text="$1"
	if [[ "$text" =~ ([0-9]+\.[0-9]+\.[0-9]+) ]]; then
		printf '%s\n' "${BASH_REMATCH[1]}"
	fi
}

version_ge() {
	awk -v a="$1" -v b="$2" '
		function normalize(s) {
			sub(/^v/, "", s)
			sub(/[-+].*$/, "", s)
			return s
		}
		BEGIN {
			n = split(normalize(a), av, ".")
			m = split(normalize(b), bv, ".")
			for (i = 1; i <= 3; i++) {
				ai = (i <= n ? av[i] + 0 : 0)
				bi = (i <= m ? bv[i] + 0 : 0)
				if (ai > bi) exit 0
				if (ai < bi) exit 1
			}
			exit 0
		}
	'
}

if ! command -v cargo >/dev/null 2>&1; then
	echo "✗ cargo is not installed or not on PATH." >&2
	echo "  cargo-generate >= $CARGO_GENERATE_MIN_VERSION is required." >&2
	bootstrap_hint
	exit 1
fi

raw_version="$(cargo generate --version 2>/dev/null || true)"
current="$(parse_version "$raw_version")"
if [[ -z "$current" ]]; then
	echo "✗ cargo-generate is not installed or not on PATH." >&2
	echo "  Required: cargo-generate >= $CARGO_GENERATE_MIN_VERSION (pinned tested version: $CARGO_GENERATE_VERSION)." >&2
	bootstrap_hint
	exit 1
fi

if ! version_ge "$current" "$CARGO_GENERATE_MIN_VERSION"; then
	echo "✗ cargo-generate $current is older than the required minimum $CARGO_GENERATE_MIN_VERSION (pinned tested version: $CARGO_GENERATE_VERSION)." >&2
	bootstrap_hint
	exit 1
fi

if [[ "$current" != "$CARGO_GENERATE_VERSION" ]]; then
	echo "⚠  cargo-generate $current is supported (minimum $CARGO_GENERATE_MIN_VERSION), but CI and the bootstrap script pin $CARGO_GENERATE_VERSION." >&2
fi

echo "✓ cargo-generate $current (minimum $CARGO_GENERATE_MIN_VERSION)"
