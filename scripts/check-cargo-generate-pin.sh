#!/usr/bin/env bash
#
# check-cargo-generate-pin.sh - guard the central cargo-generate version pin.
#
# Ensures the pinned version/minimum in scripts/cargo-generate-version.sh stay
# in sync with cargo-generate.toml, service-template/cargo-generate.toml, the
# docs, and the CI workflows. Template-only; not shipped to generated projects.
#
# Usage:
#   scripts/check-cargo-generate-pin.sh

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname -- "$SCRIPT_DIR")"

exec python3 - "$ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
problems = []


def fail(message):
    problems.append(message)


version_file = root / "scripts" / "cargo-generate-version.sh"
if not version_file.is_file():
    print("✗ scripts/cargo-generate-version.sh is missing", file=sys.stderr)
    sys.exit(1)

version_text = version_file.read_text(encoding="utf-8")
values = {}
for match in re.finditer(
    r'^(CARGO_GENERATE_VERSION|CARGO_GENERATE_MIN_VERSION)="([^"]*)"[ \t]*$',
    version_text,
    re.M,
):
    values[match.group(1)] = match.group(2)

version = values.get("CARGO_GENERATE_VERSION")
minimum = values.get("CARGO_GENERATE_MIN_VERSION")
semver_re = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")
if not version or not semver_re.match(version):
    fail("CARGO_GENERATE_VERSION must be an exact X.Y.Z version")
if not minimum or not semver_re.match(minimum):
    fail("CARGO_GENERATE_MIN_VERSION must be an exact X.Y.Z version")


def semver_tuple(raw):
    return tuple(int(part) for part in raw.split("."))


if version and minimum and semver_re.match(version) and semver_re.match(minimum):
    if semver_tuple(version) < semver_tuple(minimum):
        fail("CARGO_GENERATE_VERSION must be >= CARGO_GENERATE_MIN_VERSION")

if version and minimum:
    for rel in ("cargo-generate.toml", "service-template/cargo-generate.toml"):
        path = root / rel
        if not path.is_file():
            fail(f"{rel} is missing")
            continue
        text = path.read_text(encoding="utf-8")
        section = re.search(
            r"(?ms)^\[template\][ \t]*\n(.*?)(?=^\[|\Z)", text
        )
        if not section:
            fail(f"{rel} has no [template] section")
            continue
        requirement = re.search(
            r'(?m)^cargo_generate_version[ \t]*=[ \t]*"([^"]+)"',
            section.group(1),
        )
        if not requirement:
            fail(f"{rel} has no [template] cargo_generate_version")
        elif requirement.group(1) != f">={minimum}":
            fail(
                f"{rel} cargo_generate_version is {requirement.group(1)!r}; "
                f"expected '>={minimum}'"
            )

for rel in (
    "scripts/install-cargo-generate.sh",
    "scripts/check-cargo-generate-version.sh",
):
    path = root / rel
    if not path.is_file():
        fail(f"{rel} is missing")
        continue
    text = path.read_text(encoding="utf-8")
    if "cargo-generate-version.sh" not in text:
        fail(f"{rel} must source scripts/cargo-generate-version.sh")
    if re.search(r"^[ \t]*CARGO_GENERATE_(?:MIN_)?VERSION=[\"']", text, re.M):
        fail(f"{rel} must not hardcode a cargo-generate version")

if version and minimum:
    docs = {
        "CONTRIBUTING.md": (
            version,
            minimum,
            "scripts/install-cargo-generate.sh",
            "scripts/check-cargo-generate-version.sh",
        ),
        "README.md.liquid": (
            version,
            minimum,
            "make bootstrap-cargo-generate",
            "scripts/install-cargo-generate.sh",
        ),
        "docs/UPGRADING.md": (
            version,
            minimum,
            "make bootstrap-cargo-generate",
        ),
    }
    for rel, required in docs.items():
        path = root / rel
        if not path.is_file():
            fail(f"{rel} is missing")
            continue
        text = path.read_text(encoding="utf-8")
        for literal in required:
            if literal not in text:
                fail(f"{rel} is missing {literal!r} from the cargo-generate docs")

    install_text = (root / "scripts" / "install-cargo-generate.sh").read_text(
        encoding="utf-8"
    )
    checksums = re.findall(r'echo "([0-9a-f]{64})"', install_text)
    if len(checksums) != 6:
        fail(
            "scripts/install-cargo-generate.sh must pin six release sha256 "
            f"checksums (found {len(checksums)})"
        )

workflows_dir = root / ".github" / "workflows"
if not workflows_dir.is_dir():
    fail(".github/workflows is missing")
else:
    for path in sorted(workflows_dir.iterdir()):
        if not path.is_file():
            continue
        text = path.read_text(encoding="utf-8")
        rel = path.relative_to(root).as_posix()
        if "cargo install cargo-generate" in text:
            fail(f"{rel} installs an unpinned cargo-generate")
        if re.search(r"^\s*CARGO_GENERATE_VERSION\s*:", text, re.M):
            fail(f"{rel} duplicates the cargo-generate version instead of using the central pin")
        if "cargo generate" in text:
            if "scripts/install-cargo-generate.sh" not in text:
                fail(f"{rel} runs cargo generate without scripts/install-cargo-generate.sh")
            if "scripts/check-cargo-generate-version.sh" not in text:
                fail(f"{rel} runs cargo generate without the version preflight")

if problems:
    for problem in problems:
        print(f"✗ {problem}", file=sys.stderr)
    sys.exit(1)
print(f"✓ cargo-generate pin {version} (minimum {minimum}) is consistent")
PY
