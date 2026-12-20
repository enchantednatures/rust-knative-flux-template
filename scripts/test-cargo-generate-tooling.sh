#!/usr/bin/env bash
#
# test-cargo-generate-tooling.sh - offline tests for the cargo-generate
# preflight, bootstrap no-op, and generation wrapper.
#
# Template-only; never shipped to generated projects.
#
# Usage:
#   bash scripts/test-cargo-generate-tooling.sh

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname -- "$SCRIPT_DIR")"

# shellcheck source=scripts/cargo-generate-version.sh
source "$SCRIPT_DIR/cargo-generate-version.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cargo-generate-tooling.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

FAKE_BIN="$TMP/bin"
mkdir -p "$FAKE_BIN"
cat >"$FAKE_BIN/cargo" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "generate" && "${2:-}" == "--version" ]]; then
  if [[ -n "${FAKE_CARGO_GENERATE_VERSION:-}" ]]; then
    echo "cargo-generate ${FAKE_CARGO_GENERATE_VERSION}"
    exit 0
  fi
  exit 1
fi
if [[ "${1:-}" == "generate" ]]; then
  if [[ -n "${FAKE_CARGO_GENERATE_LOG:-}" ]]; then
    echo "cargo generate invoked: $*" >> "$FAKE_CARGO_GENERATE_LOG"
  fi
  exit 0
fi
exit 1
SH
chmod +x "$FAKE_BIN/cargo"
ORIG_PATH="$PATH"

fail() {
	echo "✗ $*" >&2
	exit 1
}
pass() { echo "✓ $*"; }

run_check() {
	local version="$1"
	shift
	FAKE_CARGO_GENERATE_VERSION="$version" PATH="$FAKE_BIN:$ORIG_PATH" \
		bash "$SCRIPT_DIR/check-cargo-generate-version.sh" "$@"
}

expect_check_fail() {
	local label="$1" version="$2" expected="$3"
	set +e
	output="$(run_check "$version" 2>&1)"
	status=$?
	set -e
	[[ "$status" -ne 0 ]] || fail "$label: expected failure, got success"
	[[ "$output" == *"$expected"* ]] ||
		fail "$label: output did not contain '$expected': $output"
	pass "$label"
}

expect_check_fail "missing cargo-generate fails clearly" "" "not installed"
expect_check_fail "missing cargo-generate points to bootstrap" "" "install-cargo-generate.sh"
expect_check_fail "old cargo-generate fails" "0.0.1" "older than the required minimum $CARGO_GENERATE_MIN_VERSION"
expect_check_fail "old cargo-generate points to bootstrap" "0.0.1" "install-cargo-generate.sh"

if output="$(run_check "$CARGO_GENERATE_MIN_VERSION" 2>&1)"; then
	pass "minimum cargo-generate $CARGO_GENERATE_MIN_VERSION passes"
else
	fail "minimum cargo-generate should pass: $output"
fi
if output="$(run_check "$CARGO_GENERATE_VERSION" 2>&1)"; then
	[[ "$output" == *"cargo-generate $CARGO_GENERATE_VERSION"* ]] ||
		fail "pinned version success output is unclear: $output"
	pass "pinned cargo-generate $CARGO_GENERATE_VERSION passes"
else
	fail "pinned cargo-generate should pass: $output"
fi
if output="$(run_check "99.0.0" 2>&1)"; then
	[[ "$output" == *"pin $CARGO_GENERATE_VERSION"* ]] ||
		fail "newer version should warn about the pin: $output"
	pass "newer cargo-generate is accepted with a pin warning"
else
	fail "newer cargo-generate should pass: $output"
fi

LOG="$TMP/generate.log"
set +e
output="$(FAKE_CARGO_GENERATE_VERSION=0.0.1 FAKE_CARGO_GENERATE_LOG="$LOG" \
	PATH="$FAKE_BIN:$ORIG_PATH" bash "$SCRIPT_DIR/generate-project.sh" --path . 2>&1)"
status=$?
set -e
[[ "$status" -ne 0 ]] || fail "generate-project must fail fast on an old CLI"
[[ ! -e "$LOG" ]] || fail "generate-project invoked cargo generate despite failing preflight"
pass "generate-project fails before running cargo generate"

if FAKE_CARGO_GENERATE_VERSION="$CARGO_GENERATE_VERSION" \
	FAKE_CARGO_GENERATE_LOG="$LOG" PATH="$FAKE_BIN:$ORIG_PATH" \
	bash "$SCRIPT_DIR/generate-project.sh" --path . --name demo >/dev/null 2>&1; then
	[[ -f "$LOG" ]] && grep -q "cargo generate invoked: generate --path . --name demo" "$LOG" ||
		fail "generate-project did not invoke cargo generate with forwarded arguments"
	pass "generate-project runs cargo generate after preflight"
else
	fail "generate-project failed with the pinned version"
fi

if output="$(FAKE_CARGO_GENERATE_VERSION="$CARGO_GENERATE_VERSION" \
	CARGO_HOME="$TMP/cargo-home" PATH="$FAKE_BIN:$ORIG_PATH" \
	bash "$SCRIPT_DIR/install-cargo-generate.sh" 2>&1)"; then
	[[ "$output" == *"already installed"* ]] ||
		fail "installer no-op output was unexpected: $output"
	pass "installer is a no-op when the pinned version is already installed"
else
	fail "installer should succeed when the pinned version is already available: $output"
fi

# Simulate a platform without a prebuilt release asset (uname -> Linux armv7l)
# and verify the installer uses the exact-version cargo install fallback.
FALLBACK_BIN="$TMP/fallback-bin"
mkdir -p "$FALLBACK_BIN"
cat >"$FALLBACK_BIN/uname" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  -s) echo Linux ;;
  -m) echo armv7l ;;
  *) echo Linux ;;
esac
SH
cat >"$FALLBACK_BIN/cargo" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == "install" ]]; then
  echo "cargo install invoked: $*" >> "${FAKE_CARGO_INSTALL_LOG:?}"
  : > "${FAKE_CARGO_INSTALL_STATE:?}"
  exit 0
fi
if [[ "${1:-}" == "generate" && "${2:-}" == "--version" ]]; then
  if [[ -f "${FAKE_CARGO_INSTALL_STATE:?}" ]]; then
    echo "cargo-generate ${FAKE_CARGO_GENERATE_VERSION:?}"
    exit 0
  fi
  exit 1
fi
exit 1
SH
chmod +x "$FALLBACK_BIN/cargo" "$FALLBACK_BIN/uname"
FALLBACK_LOG="$TMP/cargo-install-fallback.log"
FALLBACK_STATE="$TMP/cargo-install-fallback.state"
if output="$(FAKE_CARGO_GENERATE_VERSION="$CARGO_GENERATE_VERSION" \
	FAKE_CARGO_INSTALL_STATE="$FALLBACK_STATE" \
	FAKE_CARGO_INSTALL_LOG="$FALLBACK_LOG" \
	CARGO_HOME="$TMP/cargo-home-fallback" PATH="$FALLBACK_BIN:$ORIG_PATH" \
	bash "$SCRIPT_DIR/install-cargo-generate.sh" 2>&1)"; then
	[[ -f "$FALLBACK_LOG" ]] ||
		fail "installer skipped the cargo install fallback on an unsupported platform"
	grep -q "cargo install invoked: install --locked --force --version =$CARGO_GENERATE_VERSION cargo-generate" "$FALLBACK_LOG" ||
		fail "installer fallback used unexpected arguments: $(cat "$FALLBACK_LOG")"
	pass "installer falls back to exact-version cargo install on unsupported platforms"
else
	fail "installer should fall back to cargo install when no release asset exists: $output"
fi

echo "✓ cargo-generate tooling tests passed"
