#!/usr/bin/env bash
# Expand an OpenCode command template for CI (or run it locally).
#
# OpenCode V2's `opencode run` does not expand `.opencode/commands/*.md`
# slash commands; slash commands are handled by the interactive/session
# command API. This script gives CI the same templates: it strips the YAML
# frontmatter, substitutes `$ARGUMENTS`, and returns (or runs) the prompt.
#
# Usage:
#   scripts/opencode-command.sh --print <command> [args...]
#   scripts/opencode-command.sh --meta  <command>
#   scripts/opencode-command.sh --exec  <command> [args...]
#
# Environment:
#   OPENCODE_COMMAND_DIR  command directory (default: .opencode/commands)
#
# The CI path uses --print and --meta. --exec is a local convenience; it
# forwards the command's `agent` and `model` frontmatter to `opencode run`.
#
# Only `$ARGUMENTS` is substituted. Positional `$1`/`$2` placeholders and
# `!` shell blocks are intentionally not implemented here: CI templates must
# stay simple and must not execute untrusted prompt content. The TUI still
# supports both natively.
set -euo pipefail

usage() {
	cat <<'EOF'
Usage: scripts/opencode-command.sh [--print|--meta|--exec] <command> [args...]

  --print  Print the expanded prompt (default)
  --meta   Print agent=/model= metadata from the command frontmatter
  --exec   Run `opencode run` with the expanded prompt
EOF
}

mode="print"
while [ $# -gt 0 ]; do
	case "$1" in
	--print) mode="print" ;;
	--meta) mode="meta" ;;
	--exec) mode="exec" ;;
	-h | --help)
		usage
		exit 0
		;;
	--)
		shift
		break
		;;
	-*)
		echo "error: unknown option: $1" >&2
		usage >&2
		exit 2
		;;
	*) break ;;
	esac
	shift
done

if [ $# -eq 0 ]; then
	usage >&2
	exit 2
fi

command="$1"
shift
args=("$@")

case "$command" in
*/* | ..*)
	echo "error: command names must not contain path separators: $command" >&2
	exit 2
	;;
esac

dir="${OPENCODE_COMMAND_DIR:-.opencode/commands}"
file="$dir/$command.md"

if [ ! -f "$file" ]; then
	echo "error: command not found: $command ($file)" >&2
	if [ -d "$dir" ]; then
		echo "available commands:" >&2
		for candidate in "$dir"/*.md; do
			[ -e "$candidate" ] || continue
			printf '  %s\n' "$(basename "$candidate" .md)" >&2
		done
	fi
	exit 1
fi

meta=""
if head -n 1 "$file" | grep -qx -- '---'; then
	meta="$(awk 'NR == 1 && /^---[[:space:]]*$/ { fm = 1; next } fm && /^---[[:space:]]*$/ { exit } fm { print }' "$file")"
	body="$(awk 'NR == 1 && /^---[[:space:]]*$/ { fm = 1; next } fm && /^---[[:space:]]*$/ { fm = 0; body = 1; next } body { print }' "$file")"
else
	body="$(cat "$file")"
fi

body="$(printf '%s\n' "$body" | sed -e '/./,$!d')"

agent="$(printf '%s\n' "$meta" | sed -n 's/^agent:[[:space:]]*//p' | head -n 1 | sed 's/[[:space:]]*$//')"
model="$(printf '%s\n' "$meta" | sed -n 's/^model:[[:space:]]*//p' | head -n 1 | sed 's/[[:space:]]*$//')"

if [ "$mode" = "meta" ]; then
	if [ -n "$agent" ]; then printf 'agent=%s\n' "$agent"; fi
	if [ -n "$model" ]; then printf 'model=%s\n' "$model"; fi
	exit 0
fi

joined="${args[*]:-}"

if [[ "$body" == *'$ARGUMENTS'* ]]; then
	body="${body//\$ARGUMENTS/$joined}"
elif [ -n "$joined" ]; then
	body="${body%$'\n'}"$'\n\n'"$joined"
fi

if [ "$mode" = "exec" ]; then
	run_args=(--standalone --auto --archived)
	if [ -n "$model" ]; then run_args+=(--model "$model"); fi
	if [ -n "$agent" ]; then run_args+=(--agent "$agent"); fi
	printf '%s\n' "$body" | opencode run "${run_args[@]}"
	exit 0
fi

printf '%s\n' "$body"
