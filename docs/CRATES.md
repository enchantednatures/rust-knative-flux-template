# CloudEvents crates (git dependency)

The `axum-cloudevents` dependency is **not vendored** in this project. It is
consumed from the public
[`enchantednatures/axum-cloudevents`](https://github.com/enchantednatures/axum-cloudevents)
git repository, pinned to a release tag.

## Dependency

`Cargo.toml` declares:

```toml
axum-cloudevents = { git = "https://github.com/enchantednatures/axum-cloudevents", tag = "v0.1.2" }
```

The derive macro crate (`axum-cloudevents-macros`) is a path dependency inside
the crate repository, so Cargo resolves both crates from the same git checkout.
No registry configuration, index, token, or repository secret is required.

The repository is public: CI, Docker builds, and new clones can fetch it over
HTTPS without credentials.

## Updating

1. Pick a release tag (or a commit SHA) from the crate repository:

   ```bash
   git ls-remote --tags https://github.com/enchantednatures/axum-cloudevents
   ```

2. Update the tag in `Cargo.toml.liquid` and regenerate the project:

   ```bash
   cargo generate --path . --name scratch \
     --values-file ci/template-values-full.toml --allow-commands
   cd scratch && cargo update -p axum-cloudevents
   ```

   Values-file flag and format are standardized in
   [docs/GENERATION.md](GENERATION.md).

3. Run `cargo fmt --all -- --check`, `cargo clippy`, and `cargo test`.

Pin a tag rather than a branch so builds are reproducible. A commit SHA works
too (`rev = "<sha>"`) when a tag is not available.

## Docker builds

No BuildKit secret is needed:

```bash
docker build -t my-service:latest .
```

The Dockerfile fetches the git dependency during `cargo chef prepare` and the
build stages. Public HTTPS access is sufficient.

## Source and publishing

The crate source lives in
[`enchantednatures/axum-cloudevents`](https://github.com/enchantednatures/axum-cloudevents):

- `axum-cloudevents` — extractor, metadata, headers, and the re-exported derive
- `axum-cloudevents-macros` — the `CloudEventTagged` derive

Publishing the crates to a registry is handled in that repository's
`crates-v*` workflow and is independent of how this template consumes them.
Git-consumption tags (`v*`) do not trigger a registry publish.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `failed to load source for dependency axum-cloudevents` | No network access to github.com | Allow HTTPS egress to `github.com` and `codeload.github.com` |
| `no matching package named axum-cloudevents` | Tag does not contain the crate workspace | Check the tag in `Cargo.toml.liquid` |
| Docker build cannot fetch the dependency | Build network policy blocks GitHub | Allow HTTPS egress from the builder stage |

## Trademark

`axum-cloudevents` is a descriptive third-party crate name. It is not affiliated
with or endorsed by the Axum project.
