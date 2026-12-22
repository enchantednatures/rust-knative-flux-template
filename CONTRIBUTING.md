# Contributing

Thanks for taking the time to contribute.

This repository is a `cargo-generate` template: it ships a Rust service plus the
Kubernetes/Flux manifests that deploy it. Changes must keep **both** the
template repository and freshly generated projects green.

## Getting started

```bash
git clone https://github.com/enchantednatures/rust-knative-flux-template.git
cd rust-knative-flux-template

# Toolchain is pinned in rust-toolchain.toml (Rust 1.94+)
rustup show

# Install the pinned cargo-generate CLI (0.25.1; minimum 0.23.14)
./scripts/install-cargo-generate.sh

# Generate a project from a committed preset (non-interactive)
./scripts/generate-from-preset.sh lean scratch

# Or generate a project with every feature enabled and build it
./scripts/generate-project.sh --path . --name scratch \
  --values-file ci/template-values-full.toml --silent --allow-commands
cd scratch && cargo fmt --all -- --check && cargo clippy --all-targets --all-features -- -D warnings && cargo test
```

Generation, `make template-update`, and `make add-service` all run the same
preflight (`scripts/check-cargo-generate-version.sh`): they fail fast with the
bootstrap command if `cargo generate` is missing or older than 0.23.14. The
version pin lives in one place, `scripts/cargo-generate-version.sh`, and CI
installs the same pinned 0.25.1 version through
`scripts/install-cargo-generate.sh`. The generated project gets `make
bootstrap-cargo-generate` and `make check-cargo-generate` targets backed by the
same scripts; its README documents the step.

All non-interactive generation uses `--values-file` with a TOML `[values]`
table; see [`docs/GENERATION.md`](./docs/GENERATION.md) for the values-file
format and migration note for the old flag spelling.

## Generation presets

The template ships tested values presets for common architectures:

| Preset | Values file | Workload | Includes |
|--------|-------------|----------|----------|
| `lean` | root `template-values.toml` | Knative | Default profile, no optional infrastructure features |
| `knative-kafka` | `presets/knative-kafka.toml` | Knative | Kafka publishing + Kafka event source (external broker by default) |
| `deployment-kafka` | `presets/deployment-kafka.toml` | Deployment | Kafka publishing, Deployment rollout/PDB/Service settings, no Knative-only resources |

`minimal` is reserved for the scaffolding-minimal generation profile
(`generation_profile = "minimal"`, `template-values-minimal.toml`), which is
separate from the default-profile lean preset. All presets declare
`generation_profile = "default"` so every preset uses the default generation profile.

`cargo-generate` has no native preset/profile flag, so the thin wrapper maps a
preset name to the pinned values-file flag and overrides `project_name` with the
requested name:

```bash
./scripts/generate-from-preset.sh --list
./scripts/generate-from-preset.sh lean my-service
./scripts/generate-from-preset.sh knative-kafka events-api
./scripts/generate-from-preset.sh deployment-kafka worker-api --destination /tmp/out
```

Preset names must be plain lowercase identifiers (for example `../...` is
rejected). The wrapper runs through `scripts/generate-project.sh`, which
preflights `cargo-generate` via `scripts/check-cargo-generate-version.sh`.

The equivalent direct invocation is:

```bash
cargo generate --path . --name my-service \
  --values-file template-values.toml --silent --allow-commands
```

Presets are template-authoring inputs (excluded from generated projects). Keep
them in sync when changing prompts: `scripts/check-template-values.sh` validates
`template-values*.toml`, `ci/template-values*.toml`, and `presets/*.toml` against
`cargo-generate.toml` (real condition parser, known keys, types, choices,
regexes, active conditionals) and can validate one file with
`--values <file>`. `scripts/test-presets.sh` renders every preset silently,
runs `cargo check --workspace`, asserts the expected feature files, and proves
Deployment suppression with a derived values file that turns Knative-only
features on; CI runs both.

Detailed project-level workflow: [`docs/CONTRIBUTING.md`](./docs/CONTRIBUTING.md).
Local environment: [`docs/DEVELOPMENT.md`](./docs/DEVELOPMENT.md).
Test strategy: [`docs/TESTING.md`](./docs/TESTING.md).
CloudEvents crates: [`docs/CRATES.md`](./docs/CRATES.md).

The `axum-cloudevents` crates are no longer vendored. Changes to them belong in
[`enchantednatures/axum-cloudevents`](https://github.com/enchantednatures/axum-cloudevents);
this template consumes the `v0.1.2` git tag, so no registry token is required.

## What CI checks

Every pull request runs:

| Workflow / job | What it proves |
|-----------------|----------------|
| `Template Generate & Validate` | 12 generation scenarios format, lint, build; the all-features project also builds in release mode, builds a Docker image, renders the chart/overlays, and runs the live-infra integration suites |
| `Generation inputs guard` | The snapshot placeholder list/version constants and every checked-in values file (`template-values*.toml`, `ci/template-values*.toml`, `presets/*.toml`) stay in sync with `cargo-generate.toml` |
| `Preset render` | Every committed preset generates silently, passes `cargo check`, and matches its feature/workload surface (including forced Knative-flag suppression in Deployment) |
| `Naming Convention Tests` | kebab-case, snake_case, and single-word project names normalize correctly across Cargo, the chart, Knative, and Docker |
| `E2E Tests` | Live Kind + Knative deployment per scenario (S3, Flagger, Postgres, cron, GHA runner) |

Run the closest checks locally before pushing:

```bash
cd <generated-project>
cargo fmt --all -- --check
cargo clippy --all-targets --all-features -- -D warnings
cargo build --release --all-features
cargo test --all-features
```

## Pull requests

1. Branch from `main`; keep the change focused.
2. Use Conventional Commits (`feat:`, `fix:`, `docs:`, `test:`, `chore:`).
3. Update documentation and the [changelog](./CHANGELOG.md) when behaviour
   changes.
4. Add or update tests. Prefer a CI-enforced test over a manual script.
5. Fill in the pull-request template, including the verification commands you
   ran and their output.

## Adding a feature flag

1. Add the prompt to `cargo-generate.toml` with a `false` default unless it is
   safe to enable everywhere.
2. Add the conditional `ignore` entries for files that must not ship when the
   flag is off.
3. Wire the manifests, source files, docs, and README section.
4. Add a row to the `generate-and-validate` matrix and, if the feature needs a
   cluster, a scenario to `template-e2e-test.yaml`.
5. Assert both the "on" and "off" shapes in the workflow steps.
6. Run `scripts/check-template-values.sh --fix` so the generation-inputs snapshot
   in `post-generate.rhai` lists the new placeholder (CI fails otherwise).
7. Update the checked-in values files (`template-values.toml`,
   `ci/template-values-full.toml`, and `presets/*.toml`) when the new
   placeholder is top-level or active; `scripts/check-template-values.sh` fails
   on drift and `scripts/test-presets.sh` renders each preset.

## Changing generation inputs

Every generated project records its answers in `.cargo-generate/values.toml`, and
`make template-update` uses them to three-way merge template changes. When you
touch the prompt surface:

- Add/rename/remove a placeholder, then run
  `scripts/check-template-values.sh --fix`.
- Update the checked-in presets (`template-values.toml` and
  `ci/template-values-full.toml`) with every placeholder active for their
  answers. `scripts/check-template-values.sh` validates both in CI and reports
  missing keys by name; test an individual values file with
  `scripts/check-template-values.sh --values <file>`.
- Bump the release in all three places the guard checks:
  `[template] version` (`cargo-generate.toml`), `TEMPLATE_VALUES_VERSION`
  (`post-generate.rhai`), and `service-template/cargo-generate.toml`.
- Tag the release (`v<version>`): it is the merge base for projects generated
  from it.
- Never add a prompt whose answer is a secret — the snapshot is committed.
- Run `scripts/test-template-values.sh` (the CI job does this) after changing the
  hook, `add-service.sh`, or `update-from-template.sh`.
- Run `scripts/test-presets.sh` after changing a prompt, preset, or generated
  workload feature wiring.

## Updating the cargo-generate pin

The tested CLI version and minimum live only in
`scripts/cargo-generate-version.sh`; `scripts/check-cargo-generate-pin.sh`
fails CI when the config, docs, or workflows drift from it. When bumping:

1. Update `CARGO_GENERATE_VERSION` (and `CARGO_GENERATE_MIN_VERSION` if the
   minimum changes) in `scripts/cargo-generate-version.sh`.
2. Update the release SHA-256 checksums in `scripts/install-cargo-generate.sh`
   for the same version (the installer verifies every download).
3. Keep `[template] cargo_generate_version` in `cargo-generate.toml` and
   `service-template/cargo-generate.toml` at the central minimum.
4. Update the documented versions in `README.md.liquid`, `CONTRIBUTING.md`,
   `docs/UPGRADING.md`, `docs/DEVELOPMENT.md`, `docs/SERVICE_TEMPLATE.md`,
   `docs/TEMPLATE_GUIDE.md`, and `scripts/README.md`, plus the `Requires:`
   headers in `scripts/update-from-template.sh`,
   `scripts/test-template-values.sh`, `scripts/test-service-renders.sh`, and
   the minimum note in `post-generate.rhai`.
5. Run `scripts/check-cargo-generate-pin.sh` and
   `scripts/test-cargo-generate-tooling.sh`.

CI never runs an unpinned `cargo install cargo-generate`; every template render
installs the central pin and runs `scripts/check-cargo-generate-version.sh`.

## Reporting bugs and requesting features

Use the issue templates. Include:

- the template version (`[template] version` in `cargo-generate.toml`, or the
  `v*` tag you generated from),
- the answers you gave to the generation prompts,
- the command that failed and its output.

Security issues must follow [`SECURITY.md`](./SECURITY.md) instead of the public
issue tracker.

## Code of conduct

Participation is governed by [`CODE_OF_CONDUCT.md`](./CODE_OF_CONDUCT.md).

## License

Contributions are accepted under the MIT license; see [`LICENSE`](./LICENSE).
