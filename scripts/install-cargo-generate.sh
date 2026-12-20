#!/usr/bin/env bash
#
# install-cargo-generate.sh - install the exact pinned cargo-generate CLI.
#
# Reads CARGO_GENERATE_VERSION from scripts/cargo-generate-version.sh, downloads
# the matching prebuilt GitHub release asset (checksum-verified) into
# ${CARGO_HOME:-$HOME/.cargo}/bin, and falls back to an exact-version
# `cargo install` on platforms without a prebuilt asset.
#
# Usage:
#   scripts/install-cargo-generate.sh
#
# Re-running is safe: an already-installed pinned version is a no-op.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
VERSION_FILE="$SCRIPT_DIR/cargo-generate-version.sh"

if [[ ! -f "$VERSION_FILE" ]]; then
	echo "✗ $VERSION_FILE not found; re-merge the template update to restore the tooling scripts." >&2
	exit 1
fi

# shellcheck source=scripts/cargo-generate-version.sh
source "$VERSION_FILE"

VERSION="$CARGO_GENERATE_VERSION"
BIN_DIR="${CARGO_HOME:-$HOME/.cargo}/bin"

usage() {
	cat <<'EOF'
Usage: scripts/install-cargo-generate.sh

Installs the exact cargo-generate version pinned in
scripts/cargo-generate-version.sh into ${CARGO_HOME:-$HOME/.cargo}/bin.
EOF
}

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
	usage
	exit 0
fi
if [[ $# -gt 0 ]]; then
	echo "Error: unknown argument: $1" >&2
	usage >&2
	exit 2
fi

if ! command -v cargo >/dev/null 2>&1; then
	echo "✗ cargo is not installed or not on PATH." >&2
	echo "  Install Rust (https://rustup.rs) before installing cargo-generate." >&2
	exit 1
fi

parse_version() {
	local text="$1"
	if [[ "$text" =~ ([0-9]+\.[0-9]+\.[0-9]+) ]]; then
		printf '%s\n' "${BASH_REMATCH[1]}"
	fi
}

installed_version() {
	local output=""
	if command -v cargo >/dev/null 2>&1; then
		output="$(cargo generate --version 2>/dev/null || true)"
	fi
	if [[ -z "$output" && -x "$BIN_DIR/cargo-generate" ]]; then
		output="$("$BIN_DIR/cargo-generate" --version 2>/dev/null || true)"
	fi
	parse_version "$output"
}

sha256_file() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | awk '{print $1}'
	elif command -v shasum >/dev/null 2>&1; then
		shasum -a 256 "$1" | awk '{print $1}'
	else
		return 1
	fi
}

fetch_to() {
	local url="$1" dest="$2"
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL --retry 3 --connect-timeout 20 -o "$dest" "$url"
	elif command -v wget >/dev/null 2>&1; then
		wget -q -O "$dest" "$url"
	else
		return 1
	fi
}

release_target() {
	local os arch libc
	os="$(uname -s)"
	arch="$(uname -m)"
	case "$os:$arch" in
	Linux:x86_64 | Linux:amd64)
		if [[ -f /etc/alpine-release ]] || { ldd --version 2>&1 || true; } | grep -qi musl; then
			echo "x86_64-unknown-linux-musl"
		else
			echo "x86_64-unknown-linux-gnu"
		fi
		;;
	Linux:aarch64 | Linux:arm64)
		if [[ -f /etc/alpine-release ]] || { ldd --version 2>&1 || true; } | grep -qi musl; then
			echo "aarch64-unknown-linux-musl"
		else
			echo "aarch64-unknown-linux-gnu"
		fi
		;;
	Darwin:x86_64)
		echo "x86_64-apple-darwin"
		;;
	Darwin:arm64 | Darwin:aarch64)
		echo "aarch64-apple-darwin"
		;;
	*)
		return 1
		;;
	esac
}

# SHA-256 digests of the pinned cargo-generate release tarballs. Update these
# together with CARGO_GENERATE_VERSION in scripts/cargo-generate-version.sh.
release_sha256() {
	case "$1" in
	x86_64-unknown-linux-gnu)
		echo "615a12f58c86bd8275c41289eb01718283894193ee59e99ebbf550d997f16fd8"
		;;
	x86_64-unknown-linux-musl)
		echo "6d2a2fb3a1892ef8befe2f9bea0db22f50a305086fa55f16b475bb595a6ee3d6"
		;;
	aarch64-unknown-linux-gnu)
		echo "574a4e20863b331b01f4b79e284dcd57bbceaf24c13e581708d9741988c77347"
		;;
	aarch64-unknown-linux-musl)
		echo "e457e191f6f99d93663b6450b9d14adcdbc95a1944202da366cfd81806996cdd"
		;;
	x86_64-apple-darwin)
		echo "a0d3cb71a13e88b537918edfa68bbf99e05fdd4e3d342dd6e9d332d4407b198c"
		;;
	aarch64-apple-darwin)
		echo "632c3cced445a203cbb881e034be5cf4caf1ea32f75271635e498a434d02429b"
		;;
	*)
		return 1
		;;
	esac
}

# Returns 0 on success, 2 on checksum mismatch (caller must not fall back), 1
# when the prebuilt asset is unavailable and a cargo install fallback is safe.
install_from_release() {
	local target="$1" expected_sha="$2"
	local tmp archive actual binary downloaded_version url
	url="https://github.com/cargo-generate/cargo-generate/releases/download/v${VERSION}/cargo-generate-v${VERSION}-${target}.tar.gz"
	tmp="$(mktemp -d "${TMPDIR:-/tmp}/cargo-generate-install.XXXXXX")"
	archive="$tmp/cargo-generate.tar.gz"

	if ! fetch_to "$url" "$archive"; then
		rm -rf "$tmp"
		return 1
	fi
	if ! actual="$(sha256_file "$archive" 2>/dev/null)"; then
		echo "⚠  sha256sum/shasum not found; cannot verify $url" >&2
		rm -rf "$tmp"
		return 1
	fi
	if [[ "$actual" != "$expected_sha" ]]; then
		echo "✗ checksum mismatch for $url" >&2
		echo "  expected: $expected_sha" >&2
		echo "  actual:   $actual" >&2
		rm -rf "$tmp"
		return 2
	fi
	if ! tar -xzf "$archive" -C "$tmp" cargo-generate; then
		echo "⚠  could not extract cargo-generate from $url" >&2
		rm -rf "$tmp"
		return 1
	fi
	binary="$tmp/cargo-generate"
	chmod +x "$binary"
	downloaded_version="$(parse_version "$("$binary" --version 2>/dev/null || true)")"
	if [[ "$downloaded_version" != "$VERSION" ]]; then
		echo "⚠  downloaded binary reported version '${downloaded_version:-unknown}' (expected $VERSION); falling back to cargo install" >&2
		rm -rf "$tmp"
		return 1
	fi
	mkdir -p "$BIN_DIR"
	install -m 0755 "$binary" "$BIN_DIR/cargo-generate"
	rm -rf "$tmp"
	return 0
}

current="$(installed_version)"
if [[ "$current" == "$VERSION" ]]; then
	echo "✓ cargo-generate $VERSION already installed"
	exit 0
fi

status=1
if target="$(release_target 2>/dev/null)" && expected_sha="$(release_sha256 "$target")"; then
	status=0
	echo "→ Installing cargo-generate $VERSION ($target release binary)..."
	install_from_release "$target" "$expected_sha" || status=$?
fi
if [[ "$status" -eq 2 ]]; then
	exit 1
fi
if [[ "$status" -ne 0 ]]; then
	echo "→ Installing cargo-generate $VERSION with cargo install (builds from source)..."
	if ! cargo install --locked --force --version "=$VERSION" cargo-generate; then
		echo "✗ Failed to install cargo-generate $VERSION." >&2
		exit 1
	fi
fi

resolved="$(command -v cargo-generate || true)"
path_added=0
if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
	export PATH="$BIN_DIR:$PATH"
	path_added=1
else
	export PATH="$BIN_DIR:$PATH"
fi
verified_output="$(cargo generate --version 2>/dev/null || true)"
verified_version="$(parse_version "$verified_output")"
if [[ "$verified_version" != "$VERSION" ]]; then
	echo "✗ Installed cargo-generate in $BIN_DIR, but 'cargo generate --version' returned '${verified_output:-nothing}'." >&2
	echo "  Ensure $BIN_DIR is on PATH and re-run this script." >&2
	exit 1
fi
if [[ -n "$resolved" && "$resolved" != "$BIN_DIR/cargo-generate" ]]; then
	echo "⚠  Another cargo-generate exists at $resolved; put $BIN_DIR first in PATH." >&2
fi
echo "✓ Installed cargo-generate $VERSION to $BIN_DIR/cargo-generate"
if [[ "$path_added" == 1 ]]; then
	echo "  Add it to PATH: export PATH=\"$BIN_DIR:\$PATH\""
fi
