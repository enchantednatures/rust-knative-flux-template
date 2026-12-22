#!/usr/bin/env bash
#
# add-dataflow-service.sh - generate a Timely Dataflow Kafka stream-processing
# service using the dataflow-template sub-template.
#
# This is a thin wrapper around scripts/add-service.sh so workspace-member
# detection, manifest validation, overlay registration, image-update wiring,
# and generation-input snapshots are shared rather than duplicated.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
exec bash "$SCRIPT_DIR/add-service.sh" --template dataflow-template "$@"
