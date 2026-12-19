# Central cargo-generate CLI pin for this template.
#
# Sourced by scripts/install-cargo-generate.sh and
# scripts/check-cargo-generate-version.sh. The template configs in
# cargo-generate.toml and service-template/cargo-generate.toml express the
# minimum, and scripts/check-cargo-generate-pin.sh keeps this file, the configs,
# docs, and CI in sync.
#
# Supported/tested minimum. Array placeholders in conditionals need 0.23.14+.
CARGO_GENERATE_MIN_VERSION="0.23.14"
# Exact version installed by `make bootstrap-cargo-generate` and CI.
CARGO_GENERATE_VERSION="0.25.1"
