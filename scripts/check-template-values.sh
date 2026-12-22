#!/usr/bin/env bash
#
# check-template-values.sh - keep the generation-inputs snapshot in sync and
# validate checked-in values presets against cargo-generate.toml.
#
# `post-generate.rhai` writes `.cargo-generate/values.toml` in every generated
# project so `make template-update` can re-render the template with the original
# answers. cargo-generate's Rhai API has no variable enumeration, so the hook
# carries an explicit placeholder list; this script is the guard that keeps that
# list identical to `cargo-generate.toml`.
#
# Checks:
#   1. every placeholder declared in `cargo-generate.toml` (top-level and inside
#      any `[conditional.*.placeholders]` section) appears in the hook list,
#      with no extras and no duplicates, in the same order;
#   2. the hook's TEMPLATE_VALUES_VERSION equals `[template] version`;
#   3. the hook writes `.cargo-generate/values.toml`;
#   4. `.cargo-generate/.gitkeep` exists (it creates the directory the hook
#      writes into, because Rhai's file module cannot create directories);
#   5. checked-in presets (`template-values.toml`, `template-values*.toml`,
#      `ci/template-values*.toml`, `presets/*.toml`) provide every placeholder
#      active for their answers, with no unknown keys and valid
#      types/choices/regexes, and use TOML with a non-empty `[values]` table. A
#      placeholder added without updating a preset fails CI; `--values <file>`
#      validates one file directly (for example a project snapshot or an ad-hoc
#      values file);
#   6. active docs, workflows, and scripts do not use the legacy
#      `--template-values-file` flag spelling.
#
# Usage:
#   scripts/check-template-values.sh          # verify (CI + pre-commit)
#   scripts/check-template-values.sh --fix    # rewrite the hook list/version
#   scripts/check-template-values.sh --values <file>
#
# `--fix` repairs checks 1-4 (placeholder/version drift and the .gitkeep file);
# checks 5-6 still fail the run if they find a problem.
#
# Requires: bash, python3 (3.11+ for tomllib, or the `tomli` package).
# Template-only; not shipped to generated projects.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname -- "$SCRIPT_DIR")"
MODE=""
VALUES_FILE=""

while [[ $# -gt 0 ]]; do
	case "$1" in
	--fix)
		[[ -z "$MODE" && -z "$VALUES_FILE" ]] || {
			echo "Usage: $(basename "$0") [--fix] [--values <file>]" >&2
			exit 2
		}
		MODE="--fix"
		shift
		;;
	--values)
		[[ -z "$MODE" && -z "$VALUES_FILE" && -n "${2:-}" ]] || {
			echo "Usage: $(basename "$0") [--fix] [--values <file>]" >&2
			exit 2
		}
		VALUES_FILE="$2"
		shift 2
		;;
	-h | --help)
		awk 'NR > 1 && /^set -euo pipefail/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"
		exit 0
		;;
	*)
		echo "Usage: $(basename "$0") [--fix] [--values <file>]" >&2
		exit 2
		;;
	esac
done

exec python3 - "$ROOT" "$MODE" "$VALUES_FILE" <<'PY'
import pathlib
import re
import sys

try:
    import tomllib
except ModuleNotFoundError:  # Python < 3.11
    try:
        import tomli as tomllib  # type: ignore[no-redef]
    except ModuleNotFoundError:
        print(
            "✗ python3 >= 3.11 (tomllib) or the tomli package is required",
            file=sys.stderr,
        )
        sys.exit(1)

root = pathlib.Path(sys.argv[1])
fix = sys.argv[2] == "--fix"
values_arg = sys.argv[3]

cfg_path = root / "cargo-generate.toml"
hook_path = root / "post-generate.rhai"
keep_path = root / ".cargo-generate" / ".gitkeep"
values_rel = ".cargo-generate/values.toml"

START = "// BEGIN TEMPLATE VALUES PLACEHOLDERS"
END = "// END TEMPLATE VALUES PLACEHOLDERS"


def fail(message: str) -> None:
    print(f"✗ {message}", file=sys.stderr)
    sys.exit(1)


def warn(message: str) -> None:
    print(f"⚠  {message}", file=sys.stderr)


cfg = cfg_path.read_text(encoding="utf-8")
hook = hook_path.read_text(encoding="utf-8")

# 1. Placeholders declared in cargo-generate.toml, in file order. Placeholder
#    definitions are single-line tables that start at column 0 in both the
#    top-level [placeholders] section and every conditional block.
placeholders: list[str] = []
for match in re.finditer(r"(?m)^([a-z][a-z0-9_]*)[ \t]*=[ \t]*\{[ \t]*prompt", cfg):
    name = match.group(1)
    if name not in placeholders:
        placeholders.append(name)

template_section = re.search(r"(?ms)^\[template\][ \t]*$(.*?)(?=^\[|\Z)", cfg)
template_version = None
if template_section:
    version_match = re.search(r'(?m)^version[ \t]*=[ \t]*"([^"]*)"', template_section.group(1))
    if version_match:
        template_version = version_match.group(1)

if not placeholders:
    fail("no placeholders found in cargo-generate.toml")
if template_version is None:
    fail("[template] version not found in cargo-generate.toml")

# ── Values-file schema validation ─────────────────────────────────────────

try:
    cfg_data = tomllib.loads(cfg)
except tomllib.TOMLDecodeError as err:
    fail(f"cannot parse cargo-generate.toml: {err}")

placeholder_order: list[str] = []
placeholder_specs: dict[str, list[tuple[str | None, dict]]] = {}


def collect_placeholders(section: dict, condition: str | None) -> None:
    for name, spec in section.items():
        if name not in placeholder_order:
            placeholder_order.append(name)
        placeholder_specs.setdefault(name, []).append((condition, spec))


collect_placeholders(cfg_data.get("placeholders", {}), None)
conditional_blocks: list[tuple[str, list[str]]] = []
for expr, block in (cfg_data.get("conditional") or {}).items():
    if not isinstance(block, dict) or "placeholders" not in block:
        continue
    names = list(block["placeholders"].keys())
    conditional_blocks.append((expr, names))
    collect_placeholders(block["placeholders"], expr)


class UnknownValue(Exception):
    """A condition referenced a placeholder that is not defined yet."""


class ConditionError(Exception):
    """A conditional expression is malformed or uses unsupported syntax."""


TOKEN_RE = re.compile(
    r"""\s*(?:
        (?P<op>&&|\|\||==|!=|!|\(|\)|\.)
      | "(?P<dstr>(?:\\.|[^"\\])*)"
      | '(?P<sstr>(?:\\.|[^'\\])*)'
      | (?P<ident>[A-Za-z_][A-Za-z0-9_]*)
    )""",
    re.VERBOSE,
)


def unescape_string(text: str) -> str:
    return re.sub(r"\\(.)", r"\1", text)


def tokenize(expr: str) -> list[tuple[str, str]]:
    tokens: list[tuple[str, str]] = []
    pos = 0
    while pos < len(expr):
        if expr[pos:].strip() == "":
            break
        match = TOKEN_RE.match(expr, pos)
        if not match:
            raise ConditionError(f"cannot tokenize condition at {expr[pos:]!r}")
        pos = match.end()
        if match.group("op") is not None:
            tokens.append(("op", match.group("op")))
        elif match.group("dstr") is not None:
            tokens.append(("str", unescape_string(match.group("dstr"))))
        elif match.group("sstr") is not None:
            tokens.append(("str", unescape_string(match.group("sstr"))))
        elif match.group("ident") is not None:
            tokens.append(("ident", match.group("ident")))
    return tokens


class Parser:
    def __init__(self, tokens: list[tuple[str, str]]) -> None:
        self.tokens = tokens
        self.pos = 0

    def peek(self) -> tuple[str, str] | None:
        return self.tokens[self.pos] if self.pos < len(self.tokens) else None

    def take(self) -> tuple[str, str]:
        token = self.peek()
        if token is None:
            raise ConditionError("unexpected end of condition")
        self.pos += 1
        return token

    def accept(self, kind: str, value: str) -> bool:
        token = self.peek()
        if token == (kind, value):
            self.pos += 1
            return True
        return False

    def parse(self):
        node = self.parse_or()
        if self.peek() is not None:
            raise ConditionError(f"unexpected token {self.peek()!r}")
        return node

    def parse_or(self):
        node = self.parse_and()
        while self.accept("op", "||"):
            node = ("or", node, self.parse_and())
        return node

    def parse_and(self):
        node = self.parse_not()
        while self.accept("op", "&&"):
            node = ("and", node, self.parse_not())
        return node

    def parse_not(self):
        if self.accept("op", "!"):
            return ("not", self.parse_not())
        return self.parse_comparison()

    def parse_comparison(self):
        left = self.parse_primary()
        token = self.peek()
        if token in (("op", "=="), ("op", "!=")):
            op = self.take()[1]
            right = self.parse_primary()
            return ("cmp", op, left, right)
        return left

    def parse_primary(self):
        token = self.take()
        kind, value = token
        if kind == "op" and value == "(":
            node = self.parse_or()
            if not self.accept("op", ")"):
                raise ConditionError("missing closing parenthesis")
            return node
        if kind == "str":
            return ("lit", value)
        if kind == "ident":
            if value == "true":
                return ("lit", True)
            if value == "false":
                return ("lit", False)
            if self.accept("op", "."):
                method = self.take()
                if method != ("ident", "contains"):
                    raise ConditionError(f"unsupported method {method!r}")
                if not self.accept("op", "("):
                    raise ConditionError("expected '(' after contains")
                argument = self.take()
                if argument[0] != "str":
                    raise ConditionError("contains expects a string literal")
                if not self.accept("op", ")"):
                    raise ConditionError("missing closing parenthesis")
                return ("contains", value, argument[1])
            return ("var", value)
        raise ConditionError(f"unexpected token {token!r}")


AST_CACHE: dict[str, object] = {}


def parse_condition(expr: str):
    if expr not in AST_CACHE:
        AST_CACHE[expr] = Parser(tokenize(expr)).parse()
    return AST_CACHE[expr]


def evaluate(node, env: dict[str, object]) -> bool:
    kind = node[0]
    if kind == "lit":
        return bool(node[1])
    if kind == "var":
        name = node[1]
        if name not in env:
            raise UnknownValue(name)
        return bool(env[name])
    if kind == "not":
        return not evaluate(node[1], env)
    if kind == "and":
        if not evaluate(node[1], env):
            return False
        return evaluate(node[2], env)
    if kind == "or":
        if evaluate(node[1], env):
            return True
        return evaluate(node[2], env)
    if kind == "cmp":
        op = node[1]
        left = evaluate_raw(node[2], env)
        right = evaluate_raw(node[3], env)
        return left == right if op == "==" else left != right
    if kind == "contains":
        name, needle = node[1], node[2]
        if name not in env:
            raise UnknownValue(name)
        value = env[name]
        if not isinstance(value, list):
            raise ConditionError(f"{name}.contains on non-array")
        return needle in value
    raise ConditionError(f"unknown AST node {kind!r}")


def evaluate_raw(node, env: dict[str, object]):
    kind = node[0]
    if kind == "lit":
        return node[1]
    if kind == "var":
        name = node[1]
        if name not in env:
            raise UnknownValue(name)
        return env[name]
    return evaluate(node, env)


def condition_matches(expr: str, env: dict[str, object]) -> bool:
    try:
        node = parse_condition(expr)
    except ConditionError as err:
        fail(f"cannot parse conditional {expr!r}: {err}")
    try:
        return bool(evaluate(node, env))
    except UnknownValue:
        # cargo-generate ignores conditionals whose expression cannot be
        # evaluated yet (for example, a variable from an inactive branch).
        return False
    except ConditionError as err:
        fail(f"cannot evaluate conditional {expr!r}: {err}")


def type_error(name: str, value, spec: dict) -> str | None:
    expected = spec.get("type", "string")
    if expected == "bool":
        if not isinstance(value, bool):
            return f"`{name}` must be a bool (got {type(value).__name__})"
    elif expected in ("string", "text", "editor"):
        if not isinstance(value, str):
            return f"`{name}` must be a string (got {type(value).__name__})"
    elif expected == "array":
        if not isinstance(value, list) or not all(isinstance(item, str) for item in value):
            return f"`{name}` must be an array of strings"
    choices = spec.get("choices")
    if choices:
        items = value if isinstance(value, list) else [value]
        for item in items:
            if item not in choices:
                return f"`{name}` value {item!r} is not one of {choices!r}"
    regex = spec.get("regex")
    if regex:
        pattern = re.compile(regex)
        items = value if isinstance(value, list) else [value]
        for item in items:
            if isinstance(item, str) and not pattern.search(item):
                return f"`{name}` value {item!r} does not match /{regex}/"
    return None


def validate_values(path: pathlib.Path, label: str) -> bool:
    try:
        raw = path.read_text(encoding="utf-8")
    except OSError as err:
        print(f"✗ {label}: cannot read file: {err}", file=sys.stderr)
        return False
    try:
        data = tomllib.loads(raw)
    except tomllib.TOMLDecodeError as err:
        print(f"✗ {label}: invalid TOML: {err}", file=sys.stderr)
        return False
    extra_sections = sorted(set(data) - {"values"})
    if extra_sections:
        print(
            f"✗ {label}: unexpected top-level section(s): "
            + ", ".join(extra_sections),
            file=sys.stderr,
        )
        return False
    values = data.get("values")
    if not isinstance(values, dict):
        print(f"✗ {label}: missing [values] table", file=sys.stderr)
        return False
    if not values:
        print(f"✗ {label}: [values] table must not be empty", file=sys.stderr)
        return False

    errors: list[str] = []
    for key in values:
        if key not in placeholder_specs:
            errors.append(f"unknown placeholder `{key}`")
            continue
        seen: set[str] = set()
        for _, spec in placeholder_specs[key]:
            problem = type_error(key, values[key], spec)
            if problem and problem not in seen:
                errors.append(problem)
                seen.add(problem)

    # Resolve the placeholders cargo-generate would define for these answers,
    # looping because newly active conditional blocks can reveal more prompts.
    active: set[str] = set(cfg_data.get("placeholders", {}))
    env: dict[str, object] = {}
    for _ in range(64):
        env = {}
        for name in active:
            if name in values:
                env[name] = values[name]
            else:
                for _, spec in placeholder_specs.get(name, []):
                    if "default" in spec:
                        env[name] = spec["default"]
                        break
        changed = False
        for expr, names in conditional_blocks:
            if condition_matches(expr, env):
                for name in names:
                    if name not in active:
                        active.add(name)
                        changed = True
        if not changed:
            break

    missing = [name for name in placeholder_order if name in active and name not in values]
    if missing:
        key_list = ", ".join(f"`{name}`" for name in missing)
        errors.append(f"missing required placeholder value(s): {key_list}")
    # Inactive conditional keys are not required, but an array value for an
    # inactive placeholder makes cargo-generate's provided-value pass fail
    # (it only accepts unused string/bool extras).
    for name, value in values.items():
        if name in placeholder_specs and name not in active and isinstance(value, list):
            errors.append(f"array placeholder `{name}` is inactive for these values")
            break

    if errors:
        for error in errors:
            print(f"✗ {label}: {error}", file=sys.stderr)
        return False
    print(
        f"✓ values preset {label}: {len(values)} values cover "
        f"{len(active)} active placeholder(s)"
    )
    return True


if values_arg:
    candidate = pathlib.Path(values_arg)
    if not candidate.is_absolute():
        candidate = pathlib.Path.cwd() / candidate
        if not candidate.is_file() and (root / values_arg).is_file():
            candidate = root / values_arg
    try:
        label = str(candidate.resolve().relative_to(root.resolve()))
    except ValueError:
        label = str(candidate)
    if not validate_values(candidate, label):
        sys.exit(1)
    sys.exit(0)

# 2. Hook placeholder list and version sync.

block_re = re.compile(
    rf"({re.escape(START)}\n)(.*?)({re.escape(END)})", re.DOTALL
)
block_match = block_re.search(hook)
if not block_match:
    fail(f"placeholder block markers not found in post-generate.rhai ({START} … {END})")

hook_names = re.findall(r'"([a-z0-9_]+)"', block_match.group(2))
version_match = re.search(r'(?m)^const TEMPLATE_VALUES_VERSION = "([^"]*)";', hook)
hook_version = version_match.group(1) if version_match else None

service_cfg_path = root / "service-template" / "cargo-generate.toml"
service_cfg = service_cfg_path.read_text(encoding="utf-8") if service_cfg_path.is_file() else ""
service_section = re.search(r"(?ms)^\[template\][ \t]*$(.*?)(?=^\[|\Z)", service_cfg)
service_version = None
if service_section:
    service_version_match = re.search(
        r'(?m)^version[ \t]*=[ \t]*"([^"]*)"', service_section.group(1)
    )
    if service_version_match:
        service_version = service_version_match.group(1)

dataflow_cfg_path = root / "dataflow-template" / "cargo-generate.toml"
dataflow_cfg = dataflow_cfg_path.read_text(encoding="utf-8") if dataflow_cfg_path.is_file() else ""
dataflow_section = re.search(r"(?ms)^\[template\][ \t]*$(.*?)(?=^\[|\Z)", dataflow_cfg)
dataflow_version = None
if dataflow_section:
    dataflow_version_match = re.search(
        r'(?m)^version[ \t]*=[ \t]*"([^"]*)"', dataflow_section.group(1)
    )
    if dataflow_version_match:
        dataflow_version = dataflow_version_match.group(1)

problems: list[str] = []
guard_problems: list[str] = []

# Standardized values-file flag and format (docs/GENERATION.md): checked-in
# presets must be TOML with a [values] table, and active docs/workflows/scripts
# must not use the legacy --template-values-file flag spelling.
values_patterns = (
    "template-values*.toml",
    "ci/template-values*.toml",
    "presets/*.toml",
)
values_paths = sorted(
    {
        path
        for pattern in values_patterns
        for path in root.glob(pattern)
        if path.is_file()
    }
)
if not values_paths:
    guard_problems.append(
        "no checked-in values files found (expected template-values*.toml, "
        "ci/template-values*.toml, or presets/*.toml)"
    )
for path in values_paths:
    rel = path.relative_to(root).as_posix()
    try:
        data = tomllib.loads(path.read_text(encoding="utf-8"))
    except tomllib.TOMLDecodeError as exc:
        guard_problems.append(f"{rel} is not valid TOML: {exc}")
        continue
    values_table = data.get("values")
    if not isinstance(values_table, dict) or not values_table:
        guard_problems.append(f"{rel} must contain a non-empty [values] table")

legacy_flag = "--" + "template-values-file"
legacy_allowed = {
    "docs/GENERATION.md",
    "CHANGELOG.md",
    "scripts/check-template-values.sh",
}
for path in sorted(root.rglob("*")):
    if not path.is_file():
        continue
    rel_path = path.relative_to(root)
    if any(part in {".git", "target", "generated", "specs"} for part in rel_path.parts):
        continue
    rel = rel_path.as_posix()
    if rel in legacy_allowed:
        continue
    try:
        text = path.read_text(encoding="utf-8")
    except (UnicodeDecodeError, OSError):
        continue
    if legacy_flag in text:
        guard_problems.append(
            f"{rel} uses legacy {legacy_flag}; use --values-file instead"
        )

missing = [name for name in placeholders if name not in hook_names]
extra = [name for name in hook_names if name not in placeholders]
duplicates = sorted({name for name in hook_names if hook_names.count(name) > 1})

if missing:
    problems.append("hook list is missing: " + ", ".join(missing))
if extra:
    problems.append("hook list has unknown placeholders: " + ", ".join(extra))
if duplicates:
    problems.append("hook list has duplicates: " + ", ".join(duplicates))
if not missing and not extra and not duplicates and hook_names != placeholders:
    first = next(
        i for i, (a, b) in enumerate(zip(hook_names, placeholders)) if a != b
    )
    problems.append(
        f"hook list order differs from cargo-generate.toml at index {first} "
        f"(hook: {hook_names[first]}, config: {placeholders[first]})"
    )
if hook_version is None:
    problems.append("TEMPLATE_VALUES_VERSION not found in post-generate.rhai")
elif hook_version != template_version:
    problems.append(
        f"TEMPLATE_VALUES_VERSION ({hook_version}) does not match "
        f"[template] version ({template_version}) in cargo-generate.toml"
    )
if not service_cfg_path.is_file():
    problems.append("service-template/cargo-generate.toml is missing")
elif service_version is None:
    problems.append("service-template/cargo-generate.toml has no [template] version")
elif service_version != template_version:
    problems.append(
        f"service-template version ({service_version}) does not match "
        f"[template] version ({template_version}) in cargo-generate.toml"
    )
if not dataflow_cfg_path.is_file():
    problems.append("dataflow-template/cargo-generate.toml is missing")
elif dataflow_version is None:
    problems.append("dataflow-template/cargo-generate.toml has no [template] version")
elif dataflow_version != template_version:
    problems.append(
        f"dataflow-template version ({dataflow_version}) does not match "
        f"[template] version ({template_version}) in cargo-generate.toml"
    )
if f'"{values_rel}"' not in hook:
    problems.append(f'post-generate.rhai does not write "{values_rel}"')
if not keep_path.is_file():
    problems.append(
        ".cargo-generate/.gitkeep is missing (it creates the snapshot directory; "
        "the Rhai hook cannot mkdir)"
    )

if problems and not fix:
    for problem in problems:
        print(f"✗ {problem}", file=sys.stderr)
    print(
        "\nFix the hook by hand, or regenerate the list with:\n"
        "  scripts/check-template-values.sh --fix",
        file=sys.stderr,
    )
    sys.exit(1)

if problems and fix:
    # Rewrite the list and the version constant, leaving everything else alone.
    new_block = "const TEMPLATE_VALUES_PLACEHOLDERS = [\n" + "".join(
        f'    "{name}",\n' for name in placeholders
    ) + "];\n"
    hook = hook[: block_match.start(2)] + new_block + hook[block_match.end(2):]

    if version_match:
        hook = hook.replace(
            version_match.group(0),
            f'const TEMPLATE_VALUES_VERSION = "{template_version}";',
            1,
        )
    else:
        fail("cannot fix: TEMPLATE_VALUES_VERSION constant not found")
    if f'"{values_rel}"' not in hook:
        fail(f'cannot fix: post-generate.rhai does not write "{values_rel}"')
    if not keep_path.is_file():
        keep_path.parent.mkdir(parents=True, exist_ok=True)
        keep_path.write_text("", encoding="utf-8")

    if service_cfg_path.is_file():
        if service_version is None:
            service_cfg = re.sub(
                r"(?m)^(\[template\][ \t]*$)",
                lambda m: m.group(1) + f'\nversion = "{template_version}"',
                service_cfg,
                count=1,
            )
        else:
            service_cfg = service_cfg.replace(
                f'version = "{service_version}"',
                f'version = "{template_version}"',
                1,
            )
        service_cfg_path.write_text(service_cfg, encoding="utf-8")

    if dataflow_cfg_path.is_file():
        if dataflow_version is None:
            dataflow_cfg = re.sub(
                r"(?m)^(\[template\][ \t]*$)",
                lambda m: m.group(1) + f'\nversion = "{template_version}"',
                dataflow_cfg,
                count=1,
            )
        else:
            dataflow_cfg = dataflow_cfg.replace(
                f'version = "{dataflow_version}"',
                f'version = "{template_version}"',
                1,
            )
        dataflow_cfg_path.write_text(dataflow_cfg, encoding="utf-8")

    hook_path.write_text(hook, encoding="utf-8")
    for problem in problems:
        print(f"⚙  fixed: {problem}")
    print(f"✓ post-generate.rhai now records all {len(placeholders)} placeholders")

if guard_problems:
    for problem in guard_problems:
        print(f"✗ {problem}", file=sys.stderr)
    print(
        "\nUse --values-file with a TOML [values] file; see docs/GENERATION.md.",
        file=sys.stderr,
    )
    sys.exit(1)

if problems and fix:
    sys.exit(0)

for name in placeholders:
    if len(name) > 0 and not re.fullmatch(r"[a-z][a-z0-9_]*", name):
        warn(f"unexpected placeholder name: {name}")

# 3. Validate the checked-in values presets (template-values, ci, and presets).
preset_paths: list[pathlib.Path] = []
for candidate in [
    root / "template-values.toml",
    *sorted((root / "ci").glob("template-values*.toml")),
    *sorted((root / "presets").glob("*.toml")),
]:
    if candidate.is_file() and candidate not in preset_paths:
        preset_paths.append(candidate)
if not preset_paths:
    fail("no generation values presets found (template-values.toml / ci/template-values*.toml / presets/*.toml)")
preset_ok = True
for preset in preset_paths:
    if not validate_values(preset, str(preset.relative_to(root))):
        preset_ok = False
if not preset_ok:
    sys.exit(1)

print(
    f"✓ generation inputs snapshot: {len(placeholders)} placeholders, "
    f"template version {template_version}"
)
print(f"✓ presets: {len(preset_paths)} values files validated against placeholders and conditions")
print("✓ values-file invocation: --values-file with TOML [values] presets")
PY
