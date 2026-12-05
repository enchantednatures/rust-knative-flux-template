#!/usr/bin/env bash
# Unit checks for scripts/opencode-command.sh.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$repo_root/scripts/opencode-command.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/commands"

cat >"$tmp/commands/review.md" <<'EOF'
---
description: Review demo
agent: reviewer
model: provider/model#high
---

Review $ARGUMENTS carefully.
Second line.
EOF

cat >"$tmp/commands/explain.md" <<'EOF'
Explain this code clearly.
EOF

export OPENCODE_COMMAND_DIR="$tmp/commands"

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

echo "1. substitutes \$ARGUMENTS and strips frontmatter"
out="$(bash "$script" --print review 123)"
printf '%s\n' "$out" | grep -qx 'Review 123 carefully.' ||
	fail "expected substituted prompt, got: $out"
printf '%s\n' "$out" | grep -qx 'Second line.' ||
	fail "expected body after the first line, got: $out"
if printf '%s\n' "$out" | grep -q 'description:'; then
	fail "frontmatter leaked into the prompt"
fi

echo "2. exposes agent/model metadata"
meta="$(bash "$script" --meta review)"
printf '%s\n' "$meta" | grep -qx 'agent=reviewer' ||
	fail "agent metadata missing: $meta"
printf '%s\n' "$meta" | grep -qx 'model=provider/model#high' ||
	fail "model metadata missing: $meta"

echo "3. joins multiple arguments"
out="$(bash "$script" --print review one two three)"
printf '%s\n' "$out" | grep -qx 'Review one two three carefully.' ||
	fail "expected joined arguments, got: $out"

echo "4. appends arguments when there is no placeholder"
out="$(bash "$script" --print explain src/main.rs)"
printf '%s\n' "$out" | grep -qx 'Explain this code clearly.' ||
	fail "expected template body, got: $out"
printf '%s\n' "$out" | grep -qx 'src/main.rs' ||
	fail "expected appended argument, got: $out"

echo "5. no arguments leaves a placeholder-free template unchanged"
out="$(bash "$script" --print explain)"
printf '%s\n' "$out" | grep -qx 'Explain this code clearly.' ||
	fail "expected template body, got: $out"

echo "6. unknown command fails"
if bash "$script" --print missing >/dev/null 2>&1; then
	fail "unknown command unexpectedly succeeded"
fi

echo "7. path traversal is rejected"
if bash "$script" --print ../review >/dev/null 2>&1; then
	fail "path traversal unexpectedly succeeded"
fi

echo "✓ opencode-command.sh checks passed"
