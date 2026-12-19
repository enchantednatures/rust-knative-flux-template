# Generating Projects with cargo-generate

This is the single reference for the `cargo-generate` CLI version, flag, and
values-file format used by this template, its CI, its scripts, and generated
projects.

## Supported CLI version

- **Pinned and tested CLI:** `0.25.1`. CI installs and runs this exact version.
- **Minimum supported CLI:** `0.23.14`. The root template declares this in
  `cargo-generate.toml` as `cargo_generate_version = ">=0.23.14"`; array
  placeholders in conditional expressions require it.

Install the pinned version before generating or running template updates:

```bash
cargo install cargo-generate --version 0.25.1 --locked
cargo generate --version
```

## Standard flag and values-file format

Every non-interactive invocation in this repository uses **`--values-file <FILE>`**.
The file is TOML with a top-level `[values]` table:

```toml
[values]
project_name = "my-service"
project_author = "Your Name <you@example.com>"
workload_type = "Knative"
feature_s3 = true
target_namespace = "default"
bucket_notification_events = ["put", "delete"]
```

Use TOML types: booleans without quotes, strings quoted, and arrays as TOML
arrays. Generated projects also keep `[template]` metadata in
`.cargo-generate/values.toml` (the `--name` input and template version);
cargo-generate reads the `[values]` table and ignores that extra metadata.

Examples (in the template repository):

```bash
# Lean project with every optional feature disabled
cargo generate --path . --name my-service \
  --values-file template-values.toml --silent --allow-commands

# All-features project
cargo generate --path . --name my-service \
  --values-file ci/template-values-full.toml --silent --allow-commands
```

Generated projects re-render from their recorded snapshot with the same flag:

```bash
cargo generate --path <template> --name my-service \
  --values-file .cargo-generate/values.toml --silent --allow-commands
```

`--silent` prevents interactive prompts; `--allow-commands` is required because
the template runs its `post-generate.rhai` hook. Supply every active placeholder
explicitly for predictable non-interactive output. Values with defaults may be
omitted in silent mode, but they then fall back to the template default.

## Migration note: old flag and `key=value` format

- Earlier docs in this repository used `--template-values-file`. cargo-generate
  accepts that spelling as an alias of `--values-file`, so both work on the
  supported versions, but all docs, workflows, and scripts here standardize on
  `--values-file`. Migrating is a flag-name change only; existing TOML
  `[values]` files work unchanged.
- The built-in `--help` text in cargo-generate `0.23.x` through `0.26.x` is
  stale: it says values should be in `key=value` format, one per line. The
  values **file** parser actually requires TOML with a `[values]` table. The
  `key=value` syntax belongs to individual `--define` / `-d` flags (and the
  `CARGO_GENERATE_VALUE_<NAME>` environment variables), not to `--values-file`.
- Do not run generation with versions older than `0.23.14` (for example
  `0.23.7`); they cannot evaluate the array conditionals used by the template.

## Enforcement

In the template repository, `scripts/check-template-values.sh` verifies that
checked-in values files (`template-values.toml`, `ci/template-values-full.toml`)
parse as TOML with a `[values]` table and that no active docs, workflows, or
scripts use the legacy flag spelling. CI workflows install the pinned `0.25.1`
CLI and invoke `cargo generate --values-file`.
