# Generating Projects with cargo-generate

This is the single reference for the `cargo-generate` `--values-file` flag and
values-file format used by this template, its CI, its scripts, and generated
projects.

## Supported CLI version

The minimum supported CLI is declared in `cargo-generate.toml` as
`[template] cargo_generate_version`; array placeholders in conditional
expressions require that minimum. This repository pins and CI-tests an exact
CLI version in `scripts/cargo-generate-version.sh`; install it with
`./scripts/install-cargo-generate.sh` (or `make bootstrap-cargo-generate` in a
generated project) before generating or running template updates, then verify
the installed CLI:

```bash
./scripts/check-cargo-generate-version.sh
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

Generated projects re-render from their recorded snapshot with the same flag.
Read the original `--name` from the snapshot's `[template] name` so the crate
name is preserved, and pass `--destination` so the result is written to a fresh
directory instead of nesting a new project under the current checkout (see
[docs/UPGRADING.md](UPGRADING.md)):

```bash
cargo generate --path <template> \
  --name "$(awk -F'"' '/^name = /{print $2}' .cargo-generate/values.toml)" \
  --values-file .cargo-generate/values.toml \
  --silent --allow-commands --destination /tmp/regenerated
```

`--silent` prevents interactive prompts; `--allow-commands` is required because
the template runs its `post-generate.rhai` hook. Supply every active placeholder
explicitly for predictable non-interactive output. Values with defaults may be
omitted in silent mode, but they then fall back to the template default.

## Environment selection

Generated projects choose their environments with the `env_local`, `env_dev`,
`env_staging`, and `env_prod` boolean placeholders (default `true`). Disabled
environments omit their overlays, Flux wiring, local Kind tooling, prompts, and
references; `env_local` implies dev. Values files and snapshots must record the
selection so `make template-update` preserves it. See
[docs/ENVIRONMENTS.md](ENVIRONMENTS.md) for valid combinations and how to add an
omitted environment later.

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
- Do not run generation with versions older than the minimum declared in
  `cargo-generate.toml` (for example releases predating array-conditional
  support); they cannot evaluate the array conditionals used by the template.

## Enforcement

In the template repository, `scripts/check-template-values.sh` verifies that
checked-in values files (`template-values*.toml`, `ci/template-values*.toml`,
and `presets/*.toml`) parse as TOML with a non-empty `[values]` table and that no
active docs, workflows, or scripts use the legacy flag spelling. CI workflows
invoke `cargo generate --values-file`.
