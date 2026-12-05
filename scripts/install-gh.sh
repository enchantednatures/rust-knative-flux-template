#!/usr/bin/env bash
# Install the GitHub CLI on a runner that does not already have it.
#
# The ARC `actions-runner` image is minimal, so the OpenCode workflow runs this
# before any step that calls `gh`. `ubuntu-latest` already has gh and exits
# immediately. Set GH_VERSION to pin a release; otherwise the latest release is
# used. The binary is installed into ~/.local/bin and added to $GITHUB_PATH.
set -euo pipefail

if command -v gh >/dev/null 2>&1; then
	gh --version
	exit 0
fi

BIN_DIR="${HOME}/.local/bin"
mkdir -p "$BIN_DIR"

# Prefer the distro package (Ubuntu 24.04 ships gh). Fall back to the official
# release tarball when the package is unavailable.
if sudo apt-get update -qq &&
	sudo apt-get install -y -qq gh >/dev/null 2>&1 &&
	command -v gh >/dev/null 2>&1; then
	gh --version
	exit 0
fi

case "$(uname -m)" in
x86_64) ARCH="amd64" ;;
aarch64 | arm64) ARCH="arm64" ;;
*)
	echo "::error::Unsupported architecture for gh: $(uname -m)"
	exit 1
	;;
esac

VERSION="${GH_VERSION:-}"
if [ -z "$VERSION" ]; then
	VERSION="$(curl -fsSL https://api.github.com/repos/cli/cli/releases/latest |
		sed -n 's/.*"tag_name": *"v\([^"]*\)".*/\1/p' | head -n 1)"
fi
[ -n "$VERSION" ] || {
	echo "::error::Could not determine the gh version"
	exit 1
}

TMP="$(mktemp -d)"
curl -fsSL \
	"https://github.com/cli/cli/releases/download/v${VERSION}/gh_${VERSION}_linux_${ARCH}.tar.gz" |
	tar -xz -C "$TMP"
install -m 755 "$TMP/gh_${VERSION}_linux_${ARCH}/bin/gh" "$BIN_DIR/gh"

if [ -n "${GITHUB_PATH:-}" ]; then
	echo "$BIN_DIR" >>"$GITHUB_PATH"
fi
"$BIN_DIR/gh" --version
