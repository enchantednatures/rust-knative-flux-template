#!/usr/bin/env bash
#
# add-service.sh - detect a generated project's existing infrastructure and
# compute the service-template values for a new service.
#
# This helper detects everything from LOCAL MANIFESTS, validates the requested
# options, generates the service with cargo-generate, appends the workspace
# member, and registers the service's deploy subtree in each root overlay.
# `--dry-run` prints the plan without writing or generating anything.
#
# Generation inputs are recorded in services/<slug>/.cargo-generate/values.toml
# so `make template-update NAME=<slug>` can re-render and three-way merge the
# service template later.
#
# Cluster probing is OPT-IN: `--probe-cluster` performs read-only kubectl
# queries for CNPG/Kafka/Redpanda; the default never reads a kubeconfig.
#
# Usage:
#   scripts/add-service.sh --name orders-api [options]
#
# Options:
#   --name <slug>                 Service slug (kebab-case; required)
#   --workload knative|deployment Workload kind (default: knative)
#   --workload-strategy <type>    Deployment update strategy: RollingUpdate
#                                 (default) or Recreate (Deployment only)
#   --disable-pdb / --no-pdb     Disable the PodDisruptionBudget for
#                                 multi-replica Deployments (Deployment only)
#   --enable-pdb / --pdb          Enable the PodDisruptionBudget (default)
#   --redis / --no-redis          Reuse the project-level Redis (default: detected)
#   --postgres / --no-postgres    Reuse the CNPG cluster
#   --s3 / --no-s3                Reuse the project app-data bucket claim
#   --kafka-publish / --no-kafka-publish
#                                 Publish events to Kafka
#   --kafka-source / --no-kafka-source
#                                 Consume events via a Knative KafkaSource
#   --enable-flagger / --no-flagger
#                                 Enable Flagger canary promotion (Knative only)
#   --enable-service-account / --no-enable-service-account
#                                 Generate a service-scoped ServiceAccount and
#                                 minimal Role/RoleBinding
#   --service-account-cluster-wide / --no-service-account-cluster-wide
#                                 Use ClusterRole/ClusterRoleBinding instead of
#                                 Role/RoleBinding (requires --enable-service-account)
#   --service-account-api-group <group>
#                                 API group for RBAC rules (empty = core group)
#   --service-account-resources <csv>
#                                 Comma-separated RBAC resources (default: configmaps)
#   --service-account-verbs <csv> Comma-separated RBAC verbs
#                                 (default: get,list,watch)
#   --kafka-broker <host:port>    Override the detected broker for all envs
#                                 (alias: --kafka-broker-url)
#   --kafka-topic <name>          Shared Kafka topic fallback (default: <slug>-events)
#   --kafka-publish-topic <name>  Topic used by the event publisher
#                                 (default: the --kafka-topic value)
#   --kafka-consumer-group <name> Kafka consumer group (default: <slug>-consumers)
#   --kafka-source-topic <name>   Topic consumed by the Knative KafkaSource
#                                 (default: the --kafka-topic value)
#   --replicas <n>                Deployment replica override for all envs
#                                 (Deployment workloads only)
#   --disable-pdb                 Do not render a PodDisruptionBudget
#                                 (Deployment workloads only)
#   --service-account <name>      Render a ServiceAccount named <name> and bind
#                                 the workload to it
#   --probe-cluster               Probe the current cluster read-only (opt-in)
#   --no-probe                    Compatibility no-op (probing is off by default)
#   --dry-run                     Print the plan; change nothing
#   --force                       Proceed despite resource-name collisions
#                                 (existing resources may be pruned) and allow
#                                 overwriting a non-empty services/<slug> dir
#   --help                        Show this help
#
# Environment overrides:
#   KAFKA_BROKER_URL              Same as --kafka-broker
#   TEMPLATE_GIT_URL              Overrides TEMPLATE_REPO_URL from
#                                 scripts/service-template.env
#   SERVICE_TEMPLATE_REF          Overrides TEMPLATE_REF from that file
#
# Requires: bash, yq (mikefarah v4). python3 is used when cargo metadata works,
# with a manifest-parsing fallback.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"

# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

TEMPLATE_SUBFOLDER="service-template"
NAME=""
WORKLOAD="knative"
WORKLOAD_STRATEGY="RollingUpdate"
WORKLOAD_STRATEGY_SET=""
PDB_ENABLED=true
PDB_SET=""
REDIS_SET=""
POSTGRES_SET=""
S3_SET=""
KAFKA_PUBLISH_SET=""
KAFKA_SOURCE_SET=""
FLAGGER_SET=""
SERVICE_ACCOUNT_SET=""
SERVICE_ACCOUNT_CLUSTER_WIDE_SET=""
SERVICE_ACCOUNT_API_GROUP=""
SERVICE_ACCOUNT_RESOURCES="configmaps"
SERVICE_ACCOUNT_VERBS="get,list,watch"
KAFKA_BROKER_OVERRIDE="${KAFKA_BROKER_URL:-}"
KAFKA_TOPIC_OVERRIDE=""
KAFKA_PUBLISH_TOPIC_OVERRIDE=""
KAFKA_CONSUMER_GROUP_OVERRIDE=""
KAFKA_SOURCE_TOPIC_OVERRIDE=""
REPLICAS_OVERRIDE=""
DISABLE_PDB=0
DISABLE_PDB_CLI=0
SERVICE_ACCOUNT=""
KAFKA_CONSUMER=""
KAFKA_CONSUMER_SET=0
TIMELY_WORKERS="1"
LAKEHOUSE=false
LAKEHOUSE_SET=""
GRAVITINO_URI="http://gravitino:9001/iceberg/"
LAKEHOUSE_WAREHOUSE=""
KNATIVE_MIN_SCALE="1"
KNATIVE_MAX_SCALE="1"
PROBE_CLUSTER=0
DRY_RUN=0
FORCE=0

usage() {
	if [[ "$TEMPLATE_SUBFOLDER" == "dataflow-template" ]]; then
		cat <<'EOF'
add-dataflow-service.sh - generate a Timely Dataflow Kafka stream-processing service

Usage:
  scripts/add-dataflow-service.sh --name <slug> [options]

Options:
  --name <slug>                     Service slug (kebab-case; required)
  --workload knative|deployment     Workload kind (default: knative)
  --kafka-consumer direct|knative-source
                                    Ingestion path (default: direct)
  --direct-kafka                    Alias for --kafka-consumer direct
  --kafka-source / --no-kafka-source
                                    Use / do not use a Knative KafkaSource
  --kafka-topic <name>              Override the topic (default: <slug>-events)
  --kafka-consumer-group <name>     Override the consumer group (default: <slug>-consumers)
  --kafka-broker <host:port>        Override the detected broker for all envs
  --timely-workers <n>              Timely worker threads per pod (default: 1)
  --knative-min-scale <n>           Knative minScale (must be >= 1; default: 1)
  --knative-max-scale <n>           Knative maxScale (default: 1, bounded by partitions)
  --lakehouse / --no-lakehouse      Enable the optional DataFusion + Iceberg REST path
  --gravitino-uri <url>             Iceberg REST catalog URI (default: http://gravitino:9001/iceberg/)
  --lakehouse-warehouse <uri>       Iceberg warehouse URI (default: s3://<project>-app-data/warehouse)
  --s3 / --no-s3                    Reuse the project app-data S3 claim
  --probe-cluster                   Probe the current cluster read-only (opt-in)
  --no-probe                        Compatibility no-op (probing is off by default)
  --dry-run                         Print the plan; change nothing
  --force                           Allow overwriting a non-empty services/<slug>
  --help                            Show this help

Shares workspace/overlay/snapshot registration with scripts/add-service.sh.
EOF
	else
		sed -n '2,/^[^#]/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
	fi
}

need_value() {
	local flag="$1"
	local value="${2:-}"
	if [[ -z "$value" ]]; then
		echo "Error: $flag requires a value" >&2
		exit 2
	fi
	REPLY="$value"
}

while [[ $# -gt 0 ]]; do
	case "$1" in
		--name)
			need_value "$1" "${2:-}"; NAME="$REPLY"; shift 2 ;;
		--name=*)
			NAME="${1#*=}"; shift ;;
		--template)
			need_value "$1" "${2:-}"; case "$REPLY" in
				dataflow|dataflow-template) TEMPLATE_SUBFOLDER="dataflow-template" ;;
				service|service-template) TEMPLATE_SUBFOLDER="service-template" ;;
				*) echo "Error: --template must be service-template or dataflow-template" >&2; exit 2 ;;
			esac; shift 2 ;;
		--template=*)
			case "${1#*=}" in
				dataflow|dataflow-template) TEMPLATE_SUBFOLDER="dataflow-template" ;;
				service|service-template) TEMPLATE_SUBFOLDER="service-template" ;;
				*) echo "Error: --template must be service-template or dataflow-template" >&2; exit 2 ;;
			esac; shift ;;
		--workload)
			need_value "$1" "${2:-}"; WORKLOAD="$REPLY"; shift 2 ;;
		--workload=*)
			WORKLOAD="${1#*=}"; shift ;;
		--workload-strategy)
			need_value "$1" "${2:-}"; WORKLOAD_STRATEGY="$REPLY"; WORKLOAD_STRATEGY_SET=true; shift 2 ;;
		--workload-strategy=*)
			WORKLOAD_STRATEGY="${1#*=}"; WORKLOAD_STRATEGY_SET=true; shift ;;
		--disable-pdb|--no-pdb)
			DISABLE_PDB=1; DISABLE_PDB_CLI=1; PDB_ENABLED=false; PDB_SET=true; shift ;;
		--enable-pdb|--pdb)
			DISABLE_PDB=0; PDB_ENABLED=true; PDB_SET=true; shift ;;
		--redis)
			REDIS_SET=true; shift ;;
		--no-redis)
			REDIS_SET=false; shift ;;
		--postgres)
			POSTGRES_SET=true; shift ;;
		--no-postgres)
			POSTGRES_SET=false; shift ;;
		--s3)
			S3_SET=true; shift ;;
		--no-s3)
			S3_SET=false; shift ;;
		--kafka-publish)
			KAFKA_PUBLISH_SET=true; shift ;;
		--no-kafka-publish)
			KAFKA_PUBLISH_SET=false; shift ;;
		--kafka-source)
			KAFKA_SOURCE_SET=true; shift ;;
		--no-kafka-source)
			KAFKA_SOURCE_SET=false; shift ;;
		--kafka-consumer)
			need_value "$1" "${2:-}"; KAFKA_CONSUMER="$REPLY"; KAFKA_CONSUMER_SET=1; shift 2 ;;
		--kafka-consumer=*)
			KAFKA_CONSUMER="${1#*=}"; KAFKA_CONSUMER_SET=1; shift ;;
		--direct-kafka)
			KAFKA_CONSUMER="direct"; KAFKA_CONSUMER_SET=1; shift ;;
		--timely-workers)
			need_value "$1" "${2:-}"; TIMELY_WORKERS="$REPLY"; shift 2 ;;
		--timely-workers=*)
			TIMELY_WORKERS="${1#*=}"; shift ;;
		--knative-min-scale)
			need_value "$1" "${2:-}"; KNATIVE_MIN_SCALE="$REPLY"; shift 2 ;;
		--knative-min-scale=*)
			KNATIVE_MIN_SCALE="${1#*=}"; shift ;;
		--knative-max-scale)
			need_value "$1" "${2:-}"; KNATIVE_MAX_SCALE="$REPLY"; shift 2 ;;
		--knative-max-scale=*)
			KNATIVE_MAX_SCALE="${1#*=}"; shift ;;
		--lakehouse)
			LAKEHOUSE=true; LAKEHOUSE_SET=1; shift ;;
		--no-lakehouse)
			LAKEHOUSE=false; LAKEHOUSE_SET=1; shift ;;
		--gravitino-uri)
			need_value "$1" "${2:-}"; GRAVITINO_URI="$REPLY"; shift 2 ;;
		--gravitino-uri=*)
			GRAVITINO_URI="${1#*=}"; shift ;;
		--lakehouse-warehouse)
			need_value "$1" "${2:-}"; LAKEHOUSE_WAREHOUSE="$REPLY"; shift 2 ;;
		--lakehouse-warehouse=*)
			LAKEHOUSE_WAREHOUSE="${1#*=}"; shift ;;
		--enable-flagger)
			FLAGGER_SET=true; shift ;;
		--no-flagger|--no-enable-flagger)
			FLAGGER_SET=false; shift ;;
		--enable-service-account)
			SERVICE_ACCOUNT_SET=true; shift ;;
		--no-enable-service-account)
			SERVICE_ACCOUNT_SET=false; shift ;;
		--service-account-cluster-wide)
			SERVICE_ACCOUNT_CLUSTER_WIDE_SET=true; shift ;;
		--no-service-account-cluster-wide)
			SERVICE_ACCOUNT_CLUSTER_WIDE_SET=false; shift ;;
		--service-account-api-group)
			# An empty value is meaningful: it selects the core API group.
			if [[ $# -lt 2 ]]; then
				echo "Error: $1 requires a value (use '' for the core API group)" >&2
				exit 2
			fi
			SERVICE_ACCOUNT_API_GROUP="$2"; shift 2 ;;
		--service-account-api-group=*)
			SERVICE_ACCOUNT_API_GROUP="${1#*=}"; shift ;;
		--service-account-resources)
			need_value "$1" "${2:-}"; SERVICE_ACCOUNT_RESOURCES="$REPLY"; shift 2 ;;
		--service-account-resources=*)
			SERVICE_ACCOUNT_RESOURCES="${1#*=}"; shift ;;
		--service-account-verbs)
			need_value "$1" "${2:-}"; SERVICE_ACCOUNT_VERBS="$REPLY"; shift 2 ;;
		--service-account-verbs=*)
			SERVICE_ACCOUNT_VERBS="${1#*=}"; shift ;;
		--kafka-broker|--kafka-broker-url)
			need_value "$1" "${2:-}"; KAFKA_BROKER_OVERRIDE="$REPLY"; shift 2 ;;
		--kafka-broker=*|--kafka-broker-url=*)
			KAFKA_BROKER_OVERRIDE="${1#*=}"; shift ;;
		--kafka-topic)
			need_value "$1" "${2:-}"; KAFKA_TOPIC_OVERRIDE="$REPLY"; shift 2 ;;
		--kafka-topic=*)
			KAFKA_TOPIC_OVERRIDE="${1#*=}"; shift ;;
		--kafka-publish-topic)
			need_value "$1" "${2:-}"; KAFKA_PUBLISH_TOPIC_OVERRIDE="$REPLY"; shift 2 ;;
		--kafka-publish-topic=*)
			KAFKA_PUBLISH_TOPIC_OVERRIDE="${1#*=}"; shift ;;
		--kafka-consumer-group)
			need_value "$1" "${2:-}"; KAFKA_CONSUMER_GROUP_OVERRIDE="$REPLY"; shift 2 ;;
		--kafka-consumer-group=*)
			KAFKA_CONSUMER_GROUP_OVERRIDE="${1#*=}"; shift ;;
		--kafka-source-topic)
			need_value "$1" "${2:-}"; KAFKA_SOURCE_TOPIC_OVERRIDE="$REPLY"; shift 2 ;;
		--kafka-source-topic=*)
			KAFKA_SOURCE_TOPIC_OVERRIDE="${1#*=}"; shift ;;
		--replicas)
			need_value "$1" "${2:-}"; REPLICAS_OVERRIDE="$REPLY"; shift 2 ;;
		--replicas=*)
			REPLICAS_OVERRIDE="${1#*=}"; shift ;;
		--service-account)
			need_value "$1" "${2:-}"; SERVICE_ACCOUNT="$REPLY"; shift 2 ;;
		--service-account=*)
			SERVICE_ACCOUNT="${1#*=}"; shift ;;
		--probe-cluster)
			PROBE_CLUSTER=1; shift ;;
		--no-probe)
			PROBE_CLUSTER=0; shift ;;
		--dry-run)
			DRY_RUN=1; shift ;;
		--force)
			FORCE=1; shift ;;
		--help|-h)
			usage; exit 0 ;;
		--)
			shift; break ;;
		*)
			echo "Error: unknown option: $1" >&2
			echo "Run '$0 --help' for usage." >&2
			exit 2 ;;
	esac
done

case "$WORKLOAD" in
	knative|deployment) ;;
	*)
		echo "Error: --workload must be 'knative' or 'deployment' (got '$WORKLOAD')" >&2
		exit 2 ;;
esac

case "$WORKLOAD_STRATEGY" in
	RollingUpdate|rollingupdate|rolling-update|rolling_update) WORKLOAD_STRATEGY="RollingUpdate" ;;
	Recreate|recreate) WORKLOAD_STRATEGY="Recreate" ;;
	*)
		echo "Error: --workload-strategy must be 'RollingUpdate' or 'Recreate' (got '$WORKLOAD_STRATEGY')" >&2
		exit 2 ;;
esac

if [[ -z "$NAME" ]]; then
	echo "Error: --name <service-slug> is required" >&2
	echo "Run '$0 --help' for usage." >&2
	exit 2
fi

if ! command -v yq >/dev/null 2>&1; then
	echo "Error: yq (mikefarah v4) is required for manifest detection" >&2
	exit 1
fi

if [[ ! -f "$ROOT/Cargo.toml" || ! -f "$ROOT/deploy/base/helmrelease.yaml" ]]; then
	echo "Error: $ROOT does not look like a generated project" >&2
	echo "Expected Cargo.toml and deploy/base/helmrelease.yaml." >&2
	exit 1
fi

if (( DRY_RUN == 0 )); then
	if [[ ! -f "$SCRIPT_DIR/check-cargo-generate-version.sh" ]]; then
		echo "Error: scripts/check-cargo-generate-version.sh is missing; re-merge the template update to restore the tooling scripts." >&2
		exit 1
	fi
	bash "$SCRIPT_DIR/check-cargo-generate-version.sh" || exit 1
fi

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

warn() { echo "Warning: $*" >&2; }

# yq_get <expression> <file> - first non-null result, empty when absent.
yq_get() {
	local expr="$1" file="$2" value=""
	[[ -f "$file" ]] || return 0
	value="$(yq e "$expr" "$file" 2>/dev/null | head -n 1)" || value=""
	[[ "$value" == "null" ]] && value=""
	printf '%s' "$value"
}

# text_env_value <file> <ENV_NAME> - read `value:` for an env entry in a
# kustomize JSON6902 patch string (the overlay `env` list is not structured).
text_env_value() {
	local file="$1" key="$2"
	[[ -f "$file" ]] || return 0
	awk -v key="$key" '
		index($0, "- name: " key) > 0 { want = 1; next }
		want && /^[[:space:]]*-[[:space:]]*name:/ { want = 0 }
		want && /^[[:space:]]*value:/ {
			line = $0
			sub(/^[[:space:]]*value:[[:space:]]*/, "", line)
			gsub(/^["'\'']|["'\'']$/, "", line)
			print line
			exit
		}
	' "$file"
}

# overlay_bootstrap <file> - first broker after a bootstrapServers patch key.
overlay_bootstrap() {
	local file="$1"
	[[ -f "$file" ]] || return 0
	awk '
		/bootstrapServers/ { want = 1; next }
		want && /^[[:space:]]*-[[:space:]]*"?[^"[:space:]]+:[0-9]+"?[[:space:]]*$/ {
			line = $0
			sub(/^[[:space:]]*-[[:space:]]*"?/, "", line)
			sub(/"?[[:space:]]*$/, "", line)
			print line
			exit
		}
	' "$file"
}

# toml_kafka_broker <file> - broker_url inside a rendered [kafka] table.
toml_kafka_broker() {
	local file="$1"
	[[ -f "$file" ]] || return 0
	awk '
		/^[[:space:]]*\[kafka\][[:space:]]*$/ { in_kafka = 1; next }
		/^[[:space:]]*\[/ { in_kafka = 0 }
		in_kafka && /^[[:space:]]*broker_url[[:space:]]*=/ {
			line = $0
			sub(/^[^=]*=[[:space:]]*/, "", line)
			sub(/[[:space:]]*#.*$/, "", line)
			gsub(/^["'\'']|["'\'']$/, "", line)
			print line
			exit
		}
	' "$file"
}

toml_q() {
	printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

toml_str() {
	printf '%s = "%s"\n' "$1" "$(toml_q "$2")"
}

# toml_section_value <file> <section> <key>
#
# Reads a simple string value (names, versions) from a generated snapshot. Only
# used for values that never contain TOML escapes, so no unescaping is done.
toml_section_value() {
	local file="$1" section="$2" key="$3"
	[[ -f "$file" ]] || return 0
	awk -v section="$section" -v key="$key" '
		/^[[:space:]]*\[/ {
			s = $0; sub(/^[[:space:]]*\[/, "", s); sub(/\][[:space:]]*$/, "", s); next
		}
		s == section {
			line = $0
			if (line ~ ("^[[:space:]]*" key "[[:space:]]*=")) {
				sub(/^[^=]*=[[:space:]]*/, "", line); sub(/[[:space:]]+$/, "", line)
				if (line ~ /^".*"$/) { line = substr(line, 2, length(line) - 2) }
				print line; exit
			}
		}
	' "$file"
}

# app_data_storage_class <file> - storageClassName for the app-data claim.
app_data_storage_class() {
	local file="$1"
	[[ -f "$file" ]] || return 0
	awk '
		/^[[:space:]]+app-data:[[:space:]]*$/ { want = 1; next }
		want && /storageClassName:/ {
			line = $0
			sub(/^[^:]*:[[:space:]]*/, "", line)
			gsub(/^["'\'']|["'\'']$/, "", line)
			print line
			exit
		}
		want && /^[[:space:]]*[A-Za-z0-9_-]+:[[:space:]]*$/ { want = 0 }
	' "$file"
}

env_file_value() {
	local key="$1" file="$2" line=""
	[[ -f "$file" ]] || return 0
	line="$(sed -n "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*//p" "$file" | tail -n 1)"
	line="${line%\"}"; line="${line#\"}"
	line="${line%\'}"; line="${line#\'}"
	printf '%s' "$line"
}

toml_q() {
	printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

toml_str() {
	printf '%s = "%s"\n' "$1" "$(toml_q "$2")"
}

# toml_section_value <file> <section> <key>
#
# Reads a simple string value (names, versions, profile) from a generated
# snapshot. Only used for values that never contain TOML escapes, so no
# unescaping is done.
toml_section_value() {
	local file="$1" section="$2" key="$3"
	[[ -f "$file" ]] || return 0
	awk -v section="$section" -v key="$key" '
		/^[[:space:]]*\[/ {
			s = $0; sub(/^[[:space:]]*\[/, "", s); sub(/\][[:space:]]*$/, "", s); next
		}
		s == section {
			line = $0
			if (line ~ ("^[[:space:]]*" key "[[:space:]]*=")) {
				sub(/^[^=]*=[[:space:]]*/, "", line); sub(/[[:space:]]+$/, "", line)
				if (line ~ /^".*"$/) { line = substr(line, 2, length(line) - 2) }
				print line; exit
			}
		}
	' "$file"
}

workspace_packages() {
	local meta="" file="" name=""
	# Only use cargo metadata when a lockfile already exists and cannot be
	# modified (--locked): --dry-run must never write to the repository.
	if [[ -f "$ROOT/Cargo.lock" ]] && command -v cargo >/dev/null 2>&1; then
		meta="$(cargo metadata --no-deps --locked --offline --format-version 1 2>/dev/null || true)"
	fi
	if [[ -n "$meta" ]] && command -v python3 >/dev/null 2>&1; then
		printf '%s' "$meta" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for package in data.get("packages", []):
    name = package.get("name")
    if name:
        print(name)
' && return 0
	fi
	# Fallback: read package names straight from the workspace manifests.
	for file in "$ROOT/Cargo.toml" "$ROOT"/crates/*/Cargo.toml "$ROOT"/services/*/Cargo.toml; do
		[[ -f "$file" ]] || continue
		name="$(sed -n '/^\[package\]/,/^\[/s/^name[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n 1)"
		[[ -n "$name" ]] && printf '%s\n' "$name"
	done
}

# ---------------------------------------------------------------------------
# Detection (local manifests only; no kubectl)
# ---------------------------------------------------------------------------

BASE_HR="$ROOT/deploy/base/helmrelease.yaml"
OVERLAYS="$ROOT/deploy/overlays"

PROJECT_SLUG="$(yq_get 'select(.kind == "HelmRelease") | .metadata.name' "$BASE_HR")"
if [[ -z "$PROJECT_SLUG" ]]; then
	PROJECT_SLUG="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.global.fullnameOverride' "$BASE_HR")"
fi

IMAGE_REPO_REF="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.services.app.image.repository' "$BASE_HR")"
if [[ -z "$IMAGE_REPO_REF" ]]; then
	IMAGE_REPO_REF="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.services | to_entries | .[0].value.image.repository' "$BASE_HR")"
fi
if [[ -z "$PROJECT_SLUG" && -n "$IMAGE_REPO_REF" ]]; then
	PROJECT_SLUG="${IMAGE_REPO_REF##*/}"
fi
PROJECT_SLUG="${PROJECT_SLUG//_/-}"

# The service template mirrors the platform project's generation profile. A
# project without a snapshot predates profiles and uses the default profile.
ROOT_SNAPSHOT="$ROOT/.cargo-generate/values.toml"
GENERATION_PROFILE="$(toml_section_value "$ROOT_SNAPSHOT" values generation_profile)"
GENERATION_PROFILE_SRC="repo"
if [[ -z "$GENERATION_PROFILE" ]]; then
	GENERATION_PROFILE="default"
	GENERATION_PROFILE_SRC="default"
fi
case "$GENERATION_PROFILE" in
	default|minimal) ;;
	*)
		echo "Error: unsupported generation_profile '$GENERATION_PROFILE' in $ROOT_SNAPSHOT (expected 'default' or 'minimal')" >&2
		exit 1 ;;
esac

# Environment selection inherited from the project snapshot. Projects
# generated before environment toggles existed default to all enabled.
snapshot_env_flag() {
	local name="$1" value
	value="$(toml_section_value "$ROOT_SNAPSHOT" values "$name")"
	if [[ "$value" == "false" ]]; then
		printf 'false'
	else
		printf 'true'
	fi
}
ENV_LOCAL="$(snapshot_env_flag env_local)"
ENV_DEV="$(snapshot_env_flag env_dev)"
ENV_STAGING="$(snapshot_env_flag env_staging)"
ENV_PROD="$(snapshot_env_flag env_prod)"
# local implies dev (the Kind workflow renders the dev overlay); when local
# is disabled the Kind workflow is absent.
ACTIVE_ENVS=()
[[ "$ENV_DEV" == "true" || "$ENV_LOCAL" == "true" ]] && ACTIVE_ENVS+=("dev")
[[ "$ENV_STAGING" == "true" ]] && ACTIVE_ENVS+=("staging")
[[ "$ENV_PROD" == "true" ]] && ACTIVE_ENVS+=("prod")

IMAGE_REGISTRY=""
GITHUB_ORG=""
IMAGE_REPO=""
if [[ -n "$IMAGE_REPO_REF" ]]; then
	IFS='/' read -r -a _img <<< "$IMAGE_REPO_REF"
	_n=${#_img[@]}
	(( _n >= 1 )) && IMAGE_REGISTRY="${_img[0]}"
	(( _n >= 2 )) && GITHUB_ORG="${_img[1]}"
	(( _n >= 1 )) && IMAGE_REPO="${_img[$((_n - 1))]}"
fi
[[ -z "$IMAGE_REGISTRY" ]] && IMAGE_REGISTRY="ghcr.io"
[[ -z "$GITHUB_ORG" ]] && GITHUB_ORG="your-org"
[[ -z "$IMAGE_REPO" ]] && IMAGE_REPO="$PROJECT_SLUG"

env_namespace() {
	local env_name="$1"
	local overlay="$OVERLAYS/$env_name/kustomization.yaml"
	local ns=""
	# Older generated projects may still carry a global overlay namespace
	# transformer; prefer it when present.
	ns="$(yq_get '.namespace' "$overlay")"
	# Current overlays avoid the global transformer and set explicit
	# namespaces on app resources, so read the base HelmRelease instead.
	if [[ -z "$ns" && -f "$BASE_HR" ]]; then
		ns="$(yq_get 'select(.kind == "HelmRelease") | .metadata.namespace' "$BASE_HR")"
	fi
	if [[ -z "$ns" && -f "$OVERLAYS/$env_name/namespace.yaml" ]]; then
		ns="$(yq_get 'select(.kind == "Namespace") | .metadata.name' "$OVERLAYS/$env_name/namespace.yaml")"
	fi
	[[ -z "$ns" || "$ns" == "null" ]] && ns="default"
	printf '%s' "$ns"
}

NS_DEV="$(env_namespace dev)"
NS_STAGING="$(env_namespace staging)"
NS_PROD="$(env_namespace prod)"

PG_CLUSTER=""
PG_CLUSTER_SRC="default"
PG_CLUSTER_PRESENT=false
PG_FILE="$ROOT/deploy/components/postgres/postgres-cluster.yaml"
if [[ -f "$PG_FILE" ]]; then
	PG_CLUSTER="$(yq_get 'select(.kind == "Cluster") | .metadata.name' "$PG_FILE")"
	if [[ -n "$PG_CLUSTER" ]]; then
		PG_CLUSTER_SRC="repo"
		PG_CLUSTER_PRESENT=true
	fi
fi
[[ -z "$PG_CLUSTER" ]] && PG_CLUSTER="$PROJECT_SLUG-postgres"

PG_POOLER_HOST=""
PG_POOLER_SRC="default"
PG_POOLER_FILE="$ROOT/deploy/components/postgres-pooler/postgres-pooler.yaml"
if [[ -f "$PG_POOLER_FILE" ]]; then
	PG_POOLER_HOST="$(yq_get 'select(.kind == "Pooler") | .metadata.name' "$PG_POOLER_FILE")"
	[[ -n "$PG_POOLER_HOST" ]] && PG_POOLER_SRC="repo"
fi

PG_APP_SECRET="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.services.app.env[] | select(.name == "APP__POSTGRES__URL") | .valueFrom.secretKeyRef.name' "$BASE_HR")"
PG_APP_SECRET_SRC="default"
if [[ -n "$PG_APP_SECRET" ]]; then
	PG_APP_SECRET_SRC="repo"
else
	PG_APP_SECRET="${PG_CLUSTER}-app"
fi

PG_CA_SECRET="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.services.app.volumes[] | select(.secret != null) | .secret.secretName' "$BASE_HR")"
PG_CA_SECRET_SRC="default"
if [[ -n "$PG_CA_SECRET" ]]; then
	PG_CA_SECRET_SRC="repo"
else
	PG_CA_SECRET="${PG_CLUSTER}-ca"
fi

REDIS_URL="$(text_env_value "$OVERLAYS/dev/kustomization.yaml" "APP__REDIS__URL")"
REDIS_SRC="repo"
if [[ -z "$REDIS_URL" ]]; then
	REDIS_URL="redis://redis.default.svc.cluster.local:6379"
	REDIS_SRC="default"
fi
REDIS_PRESENT=false
if [[ -n "$(yq_get 'select(.kind == "HelmRelease") | .spec.values.services.app.env[] | select(.name == "APP__REDIS__URL") | .name' "$BASE_HR")" ]]; then
	REDIS_PRESENT=true
elif [[ -n "$(text_env_value "$OVERLAYS/dev/kustomization.yaml" "APP__REDIS__URL")" ]]; then
	REDIS_PRESENT=true
elif [[ -f "$ROOT/config/default.toml" ]] && grep -qE '^[[:space:]]*\[redis\][[:space:]]*$' "$ROOT/config/default.toml"; then
	REDIS_PRESENT=true
fi

OTEL_ENDPOINT="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.services.app.env[] | select(.name == "APP__TELEMETRY__OTLP_ENDPOINT") | .value' "$BASE_HR")"
OTEL_SRC="repo"
if [[ -z "$OTEL_ENDPOINT" ]]; then
	OTEL_ENDPOINT="$(text_env_value "$OVERLAYS/dev/kustomization.yaml" "APP__TELEMETRY__OTLP_ENDPOINT")"
fi
if [[ -z "$OTEL_ENDPOINT" ]]; then
	OTEL_ENDPOINT="http://otel-collector.observability.svc.cluster.local:4317"
	OTEL_SRC="default"
fi

KAFKA_DEV_OVERLAY="$(text_env_value "$OVERLAYS/dev/kustomization.yaml" "APP__KAFKA__BROKER_URL")"
KAFKA_BASE_SOURCE="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.kafka.sources | to_entries | .[0].value.bootstrapServers[0]' "$BASE_HR")"
KAFKA_CONFIG=""
for _cfg in "$ROOT/config/default.toml" "$ROOT/config/development.toml" "$ROOT/config/production.toml"; do
	KAFKA_CONFIG="$(toml_kafka_broker "$_cfg")"
	[[ -n "$KAFKA_CONFIG" ]] && break
done

KAFKA_BROKER=""
KAFKA_BROKER_SRC="default"
if [[ -n "$KAFKA_BROKER_OVERRIDE" ]]; then
	KAFKA_BROKER="$KAFKA_BROKER_OVERRIDE"
	KAFKA_BROKER_SRC="override"
elif [[ -n "$KAFKA_DEV_OVERLAY" ]]; then
	KAFKA_BROKER="$KAFKA_DEV_OVERLAY"
	KAFKA_BROKER_SRC="repo"
elif [[ -n "$KAFKA_BASE_SOURCE" ]]; then
	KAFKA_BROKER="$KAFKA_BASE_SOURCE"
	KAFKA_BROKER_SRC="repo"
elif [[ -n "$KAFKA_CONFIG" ]]; then
	KAFKA_BROKER="$KAFKA_CONFIG"
	KAFKA_BROKER_SRC="repo"
fi

KAFKA_STAGING="$(overlay_bootstrap "$OVERLAYS/staging/kustomization.yaml")"
KAFKA_STAGING_SRC="repo"
if [[ "$KAFKA_BROKER_SRC" == "override" ]]; then
	KAFKA_STAGING="$KAFKA_BROKER"
	KAFKA_STAGING_SRC="override"
elif [[ -z "$KAFKA_STAGING" ]]; then
	KAFKA_STAGING="$KAFKA_BROKER"
	KAFKA_STAGING_SRC="default"
fi
KAFKA_PROD="$(overlay_bootstrap "$OVERLAYS/prod/kustomization.yaml")"
KAFKA_PROD_SRC="repo"
if [[ "$KAFKA_BROKER_SRC" == "override" ]]; then
	KAFKA_PROD="$KAFKA_BROKER"
	KAFKA_PROD_SRC="override"
elif [[ -z "$KAFKA_PROD" ]]; then
	KAFKA_PROD="$KAFKA_BROKER"
	KAFKA_PROD_SRC="default"
fi
KAFKA_DEV="$KAFKA_BROKER"
KAFKA_DEV_SRC="$KAFKA_BROKER_SRC"

KAFKA_SOURCE_COUNT="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.kafka.sources | length' "$BASE_HR")"
KAFKA_SOURCE_COUNT="${KAFKA_SOURCE_COUNT:-0}"
KAFKA_SOURCE_PRESENT=false
if [[ "$KAFKA_SOURCE_COUNT" =~ ^[0-9]+$ ]] && (( KAFKA_SOURCE_COUNT > 0 )); then
	KAFKA_SOURCE_PRESENT=true
elif [[ -f "$ROOT/deploy/base/kafka-source.yaml" ]]; then
	KAFKA_SOURCE_PRESENT=true
fi

APP_DATA_CLAIM=false
S3_STORAGE_CLASS=""
S3_SOURCE="default"
for _env in dev staging prod; do
	_overlay="$OVERLAYS/$_env/kustomization.yaml"
	[[ -f "$_overlay" ]] || continue
	if grep -qE '^[[:space:]]+app-data:[[:space:]]*$' "$_overlay"; then
		APP_DATA_CLAIM=true
		S3_STORAGE_CLASS="$(app_data_storage_class "$_overlay")"
		[[ -n "$S3_STORAGE_CLASS" ]] && S3_SOURCE="repo"
		break
	fi
done
if [[ "$APP_DATA_CLAIM" != true ]]; then
	_app_secret="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.services.app.env[] | select(.valueFrom.secretKeyRef.name? // "" | endswith("-app-data")) | .valueFrom.secretKeyRef.name' "$BASE_HR")"
	if [[ -n "$_app_secret" ]]; then
		APP_DATA_CLAIM=true
		S3_SOURCE="repo"
	fi
fi
if [[ "$APP_DATA_CLAIM" != true ]]; then
	S3_STORAGE_CLASS="<none>"
elif [[ -z "$S3_STORAGE_CLASS" ]]; then
	S3_STORAGE_CLASS="ceph-bucket"
	S3_SOURCE="default"
fi

IMAGE_UPDATES=false
[[ -f "$ROOT/deploy/flux/image-policy.yaml" ]] && IMAGE_UPDATES=true

FLAGGER_OPERATOR=false
if [[ -f "$ROOT/deploy/flux/flagger-kustomization.yaml" ]] ||
	[[ -f "$ROOT/deploy/infrastructure/flagger/operator/helmrelease.yaml" ]] ||
	grep -q 'flagger-kustomization.yaml' "$ROOT"/deploy/flux/config/*/kustomization.yaml 2>/dev/null; then
	FLAGGER_OPERATOR=true
fi

CNPG_OPERATOR=false
if [[ -f "$ROOT/deploy/flux/cnpg-operator-kustomization.yaml" ]] ||
	[[ -f "$ROOT/deploy/infrastructure/cnpg-operator/kustomization.yaml" ]] ||
	grep -q 'cnpg-operator-kustomization.yaml' "$ROOT"/deploy/flux/config/*/kustomization.yaml 2>/dev/null; then
	CNPG_OPERATOR=true
fi

# ksvc 2.2.0 chart canary thresholds (per-service builtin metric gates). They
# inherit the platform HelmRelease values when present; per-env Prometheus URLs
# only apply to the platform's custom MetricTemplate, which added services do
# not render.
CANARY_SUCCESS_RATE_THRESHOLD="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.services.app.flagger.metrics.successRateThreshold' "$BASE_HR")"
if [[ -z "$CANARY_SUCCESS_RATE_THRESHOLD" ]]; then
	CANARY_SUCCESS_RATE_THRESHOLD="99"
	CANARY_SUCCESS_RATE_SRC="default"
else
	CANARY_SUCCESS_RATE_SRC="repo"
fi
CANARY_LATENCY_THRESHOLD_MS="$(yq_get 'select(.kind == "HelmRelease") | .spec.values.services.app.flagger.metrics.latencyP99ThresholdMs' "$BASE_HR")"
if [[ -z "$CANARY_LATENCY_THRESHOLD_MS" ]]; then
	CANARY_LATENCY_THRESHOLD_MS="500"
	CANARY_LATENCY_SRC="default"
else
	CANARY_LATENCY_SRC="repo"
fi

# Template origin: scripts/service-template.env wins, environment overrides it.
TEMPLATE_ENV_FILE="$ROOT/scripts/service-template.env"
TEMPLATE_REPO_URL=""
TEMPLATE_REF=""
TEMPLATE_URL_SRC="repo"
TEMPLATE_REF_SRC="repo"

if [[ -f "$TEMPLATE_ENV_FILE" ]]; then
	TEMPLATE_REPO_URL="$(env_file_value TEMPLATE_REPO_URL "$TEMPLATE_ENV_FILE")"
	TEMPLATE_REF="$(env_file_value TEMPLATE_REF "$TEMPLATE_ENV_FILE")"
fi
if [[ -n "${TEMPLATE_GIT_URL:-}" ]]; then
	TEMPLATE_REPO_URL="$TEMPLATE_GIT_URL"
	TEMPLATE_URL_SRC="override"
fi
if [[ -n "${SERVICE_TEMPLATE_REF:-}" ]]; then
	TEMPLATE_REF="$SERVICE_TEMPLATE_REF"
	TEMPLATE_REF_SRC="override"
fi
OPEN='{'
if [[ -z "$TEMPLATE_REPO_URL" ]] || [[ "$TEMPLATE_REPO_URL" == *"$OPEN$OPEN"* ]]; then
	cat >&2 <<'EOF'
Error: cannot determine the service-template origin.

scripts/service-template.env is missing (or still contains Liquid placeholders).
Run this helper from a generated project, or set TEMPLATE_GIT_URL explicitly.
Refusing to fall back to this application's own repository.
EOF
	exit 1
fi
if [[ -z "$TEMPLATE_REF" ]]; then
	TEMPLATE_REF="main"
	TEMPLATE_REF_SRC="default"
fi

detect_ref_kind() {
	local ref="$1" repo="$2"
	if [[ "$ref" == refs/tags/* ]]; then
		echo tag; return
	fi
	if [[ "$ref" == refs/heads/* ]]; then
		echo branch; return
	fi
	if [[ -d "$repo/.git" ]]; then
		if git -C "$repo" show-ref --verify --quiet "refs/tags/$ref"; then
			echo tag; return
		fi
		if git -C "$repo" show-ref --verify --quiet "refs/heads/$ref"; then
			echo branch; return
		fi
	fi
	if [[ "$ref" =~ ^[0-9a-f]{7,40}$ ]]; then
		echo revision; return
	fi
	if [[ "$ref" =~ ^v?[0-9]+(\.[0-9]+)*([-+][0-9A-Za-z.-]+)?$ ]]; then
		echo tag; return
	fi
	echo branch
}

REF_KIND="$(detect_ref_kind "$TEMPLATE_REF" "$TEMPLATE_REPO_URL")"
case "$REF_KIND" in
	tag) REF_FLAG="--tag"; REF_FLAG_NAME="tag" ;;
	revision) REF_FLAG="--revision"; REF_FLAG_NAME="revision" ;;
	*) REF_KIND="branch"; REF_FLAG="--branch"; REF_FLAG_NAME="branch" ;;
esac

# ---------------------------------------------------------------------------
# Opt-in cluster probe (read-only)
#
# Nothing in this section runs unless --probe-cluster was passed. Only `get`,
# `api-resources` and `cluster-info` are ever invoked: no mutating verbs, no
# secret reads, and every failure degrades to repository detection.
# ---------------------------------------------------------------------------

CNPG_CLUSTER_NAME=""
CNPG_CLUSTER_NS=""
CNPG_CLUSTER_READY=""
CNPG_CLUSTER_SRC="default"
CNPG_DATABASE_CRD="unknown"
CNPG_API_SRC="default"
CNPG_POOLER_NAME=""
CNPG_POOLER_SRC="default"
KAFKA_CLUSTER_BROKER=""
KAFKA_CLUSTER_SRC="default"
KAFKA_OPERATOR="none"
KAFKA_OPERATOR_SRC="default"
REDPANDA_CRD=false
REDPANDA_CLUSTER=""
REDPANDA_SRC="default"
STRIMZI_CRD=false
STRIMZI_KAFKA=""
STRIMZI_SRC="default"

repo_ns_match() {
	local ns="$1"
	[[ -n "$ns" ]] || return 1
	[[ "$ns" == "$NS_DEV" || "$ns" == "$NS_STAGING" || "$ns" == "$NS_PROD" ]]
}

probe_kubectl() {
	local out=""
	out="$(kubectl "$@" 2>/dev/null)" || return 1
	printf '%s' "$out"
}

probe_api_resources() {
	local out=""
	if ! out="$(probe_kubectl api-resources)"; then
		warn "cluster probe: api-resources are not readable; CRD detection skipped"
		return 0
	fi
	CNPG_API_SRC="cluster"
	if printf '%s\n' "$out" | grep -qE '(^|[[:space:]])databases\.postgresql\.cnpg\.io([[:space:]]|$)'; then
		CNPG_DATABASE_CRD=true
	else
		CNPG_DATABASE_CRD=false
	fi
	if printf '%s\n' "$out" | grep -qE '(^|[[:space:]])redpandas\.cluster\.redpanda\.com([[:space:]]|$)'; then
		REDPANDA_CRD=true
	fi
	if printf '%s\n' "$out" | grep -qE '(^|[[:space:]])kafkas\.kafka\.strimzi\.io([[:space:]]|$)'; then
		STRIMZI_CRD=true
	fi
}

probe_cnpg() {
	local json="" lines="" ns="" name="" ready=""
	local total=0 repo_count=0
	local only_ns="" only_name="" only_ready=""
	local cand_ns="" cand_name="" cand_ready=""
	if ! json="$(probe_kubectl get clusters.postgresql.cnpg.io -A -o json)"; then
		warn "cluster probe: CNPG clusters are not readable; keeping repository detection"
		return 0
	fi
	lines="$(printf '%s' "$json" | yq e '.items[]? | (.metadata.namespace // "") + "\t" + (.metadata.name // "") + "\t" + ((.status.readyInstances // 0) | tostring)' - 2>/dev/null || true)"
	while IFS=$'\t' read -r ns name ready; do
		[[ -n "$name" ]] || continue
		total=$((total + 1))
		only_ns="$ns"; only_name="$name"; only_ready="$ready"
		if repo_ns_match "$ns"; then
			repo_count=$((repo_count + 1))
			cand_ns="$ns"; cand_name="$name"; cand_ready="$ready"
		fi
	done <<< "$lines"
	local sel_ns="" sel_name="" sel_ready=""
	if (( repo_count == 1 )); then
		sel_ns="$cand_ns"; sel_name="$cand_name"; sel_ready="$cand_ready"
	elif (( repo_count == 0 && total == 1 )); then
		sel_ns="$only_ns"; sel_name="$only_name"; sel_ready="$only_ready"
	elif (( repo_count > 1 )); then
		warn "cluster probe: multiple CNPG clusters in repository namespaces; keeping repository detection"
		return 0
	elif (( total > 1 )); then
		warn "cluster probe: no CNPG cluster in repository namespaces ($NS_DEV/$NS_STAGING/$NS_PROD); keeping repository detection"
		return 0
	else
		return 0
	fi
	CNPG_CLUSTER_NAME="$sel_name"
	CNPG_CLUSTER_NS="$sel_ns"
	CNPG_CLUSTER_READY="$sel_ready"
	CNPG_CLUSTER_SRC="cluster"
	if [[ "$PG_CLUSTER_PRESENT" == true && "$CNPG_CLUSTER_NAME" != "$PG_CLUSTER" ]]; then
		warn "cluster probe: CNPG cluster '$CNPG_CLUSTER_NAME' ($CNPG_CLUSTER_NS) does not match repository cluster '$PG_CLUSTER'; keeping repository value"
		return 0
	fi
	PG_CLUSTER="$CNPG_CLUSTER_NAME"
	PG_CLUSTER_SRC="cluster"
}

probe_poolers() {
	local json="" lines="" ns="" name=""
	local total=0 ns_matches=0 name_matches=0
	local sel_ns="" sel_name="" cand_ns="" cand_name=""
	local only_ns="" only_name=""
	local target_ns="${CNPG_CLUSTER_NS:-}"
	if ! json="$(probe_kubectl get poolers.postgresql.cnpg.io -A -o json)"; then
		warn "cluster probe: CNPG poolers are not readable; keeping repository detection"
		return 0
	fi
	lines="$(printf '%s' "$json" | yq e '.items[]? | (.metadata.namespace // "") + "\t" + (.metadata.name // "")' - 2>/dev/null || true)"
	while IFS=$'\t' read -r ns name; do
		[[ -n "$name" ]] || continue
		total=$((total + 1))
		only_ns="$ns"; only_name="$name"
		if [[ -n "$PG_POOLER_HOST" && "$name" == "$PG_POOLER_HOST" ]]; then
			name_matches=$((name_matches + 1))
			sel_ns="$ns"; sel_name="$name"
		fi
		if [[ -n "$target_ns" && "$ns" == "$target_ns" ]]; then
			ns_matches=$((ns_matches + 1))
			cand_ns="$ns"; cand_name="$name"
		fi
	done <<< "$lines"
	if (( name_matches == 1 )); then
		:
	elif (( ns_matches == 1 )); then
		sel_ns="$cand_ns"; sel_name="$cand_name"
	elif (( total == 1 )); then
		sel_ns="$only_ns"; sel_name="$only_name"
	elif (( total > 1 )); then
		warn "cluster probe: multiple CNPG poolers are ambiguous; keeping repository detection"
		return 0
	else
		return 0
	fi
	[[ -n "$sel_name" ]] || return 0
	CNPG_POOLER_NAME="$sel_name"
	CNPG_POOLER_SRC="cluster"
	if [[ -n "$PG_POOLER_HOST" && "$CNPG_POOLER_NAME" != "$PG_POOLER_HOST" ]]; then
		warn "cluster probe: CNPG pooler '$CNPG_POOLER_NAME' ($sel_ns) does not match repository pooler '$PG_POOLER_HOST'; keeping repository value"
		return 0
	fi
	PG_POOLER_HOST="$CNPG_POOLER_NAME"
	PG_POOLER_SRC="cluster"
}

probe_brokers() {
	local json="" lines="" ns="" name="" port=""
	local repo_ns="" repo_svc=""
	local host="${KAFKA_BROKER%%:*}"
	if [[ -n "$KAFKA_BROKER" && "$KAFKA_BROKER" == *:* ]]; then
		if [[ "$host" =~ ^([^.]+)\.([^.]+)\.svc(\.|$) ]]; then
			repo_svc="${BASH_REMATCH[1]}"
			repo_ns="${BASH_REMATCH[2]}"
		fi
	fi
	if ! json="$(probe_kubectl get svc -A -o json)"; then
		warn "cluster probe: services are not readable; keeping repository detection"
		return 0
	fi
	lines="$(printf '%s' "$json" | yq e '.items[]? | select((.metadata.name // "") | downcase | test("kafka|redpanda")) | . as $s | ($s.spec.ports // [])[]? | select(.port == 9092 or .port == 9093) | (($s.metadata.namespace // "") + "\t" + ($s.metadata.name // "") + "\t" + (.port | tostring))' - 2>/dev/null || true)"
	declare -A broker_port=()
	local key=""
	while IFS=$'\t' read -r ns name port; do
		[[ -n "$name" && -n "$port" ]] || continue
		key="$ns/$name"
		if [[ -z "${broker_port[$key]:-}" || "$port" == "9092" ]]; then
			broker_port["$key"]="$port"
		fi
	done <<< "$lines"
	local candidates=() repo_ns_candidates=() repo_match=()
	local candidate=""
	for key in "${!broker_port[@]}"; do
		ns="${key%%/*}"; name="${key#*/}"; port="${broker_port[$key]}"
		candidate="$ns"$'\t'"$name"$'\t'"$port"
		candidates+=("$candidate")
		if [[ -n "$repo_ns" && "$ns" == "$repo_ns" ]]; then
			repo_ns_candidates+=("$candidate")
			if [[ -n "$repo_svc" && "$name" == "$repo_svc" ]]; then
				repo_match+=("$candidate")
			fi
		fi
	done
	local sel_ns="" sel_name="" sel_port="" sel_in_repo=0
	if (( ${#repo_match[@]} == 1 )); then
		IFS=$'\t' read -r sel_ns sel_name sel_port <<< "${repo_match[0]}"
		sel_in_repo=1
	elif (( ${#repo_ns_candidates[@]} == 1 )); then
		IFS=$'\t' read -r sel_ns sel_name sel_port <<< "${repo_ns_candidates[0]}"
		sel_in_repo=1
	elif (( ${#candidates[@]} == 1 )); then
		IFS=$'\t' read -r sel_ns sel_name sel_port <<< "${candidates[0]}"
	elif (( ${#candidates[@]} > 1 )); then
		warn "cluster probe: multiple Kafka/Redpanda brokers are ambiguous; keeping repository detection"
		return 0
	else
		return 0
	fi
	KAFKA_CLUSTER_BROKER="$sel_name.$sel_ns.svc.cluster.local:$sel_port"
	KAFKA_CLUSTER_SRC="cluster"
	if [[ "$KAFKA_BROKER_SRC" == "override" ]]; then
		warn "cluster probe: broker '$KAFKA_CLUSTER_BROKER' not merged because --kafka-broker was passed explicitly"
		return 0
	fi
	if (( sel_in_repo == 0 )) && [[ -n "$KAFKA_BROKER" ]]; then
		warn "cluster probe: only broker '$KAFKA_CLUSTER_BROKER' is outside repository namespace '${repo_ns:-<none>}'; keeping repository value"
		return 0
	fi
	KAFKA_BROKER="$KAFKA_CLUSTER_BROKER"
	KAFKA_BROKER_SRC="cluster"
	KAFKA_DEV="$KAFKA_BROKER"
	KAFKA_DEV_SRC="cluster"
	if [[ "$KAFKA_STAGING_SRC" == "default" ]]; then
		KAFKA_STAGING="$KAFKA_BROKER"
		KAFKA_STAGING_SRC="cluster"
	fi
	if [[ "$KAFKA_PROD_SRC" == "default" ]]; then
		KAFKA_PROD="$KAFKA_BROKER"
		KAFKA_PROD_SRC="cluster"
	fi
}

probe_kafka_operators() {
	local json="" lines="" ns="" name=""
	local found_redpanda="" found_strimzi=""
	local check_redpanda=0 check_strimzi=0
	[[ "$REDPANDA_CRD" == true || "$CNPG_API_SRC" != "cluster" ]] && check_redpanda=1
	[[ "$STRIMZI_CRD" == true || "$CNPG_API_SRC" != "cluster" ]] && check_strimzi=1
	if (( check_redpanda == 1 )); then
		if json="$(probe_kubectl get redpandas.cluster.redpanda.com -A -o json)"; then
			lines="$(printf '%s' "$json" | yq e '.items[]? | (.metadata.namespace // "") + "\t" + (.metadata.name // "")' - 2>/dev/null || true)"
			while IFS=$'\t' read -r ns name; do
				[[ -n "$name" ]] || continue
				found_redpanda="${found_redpanda:+$found_redpanda, }$name/$ns"
			done <<< "$lines"
		else
			warn "cluster probe: Redpanda clusters are not readable; keeping repository detection"
		fi
	fi
	if (( check_strimzi == 1 )); then
		if json="$(probe_kubectl get kafkas.kafka.strimzi.io -A -o json)"; then
			lines="$(printf '%s' "$json" | yq e '.items[]? | (.metadata.namespace // "") + "\t" + (.metadata.name // "")' - 2>/dev/null || true)"
			while IFS=$'\t' read -r ns name; do
				[[ -n "$name" ]] || continue
				found_strimzi="${found_strimzi:+$found_strimzi, }$name/$ns"
			done <<< "$lines"
		else
			warn "cluster probe: Strimzi Kafka clusters are not readable; keeping repository detection"
		fi
	fi
	REDPANDA_CLUSTER="${found_redpanda:-<none>}"
	[[ -n "$found_redpanda" ]] && REDPANDA_SRC="cluster"
	STRIMZI_KAFKA="${found_strimzi:-<none>}"
	[[ -n "$found_strimzi" ]] && STRIMZI_SRC="cluster"
	if [[ -n "$found_redpanda" || -n "$found_strimzi" ]]; then
		KAFKA_OPERATOR=""
		[[ -n "$found_redpanda" ]] && KAFKA_OPERATOR="redpanda"
		[[ -n "$found_strimzi" ]] && KAFKA_OPERATOR="${KAFKA_OPERATOR:+$KAFKA_OPERATOR+}strimzi"
		KAFKA_OPERATOR_SRC="cluster"
	fi
}

run_cluster_probe() {
	if ! command -v kubectl >/dev/null 2>&1; then
		warn "cluster probe requested but kubectl was not found; using repository detection only"
		return 0
	fi
	probe_api_resources
	probe_cnpg
	if [[ -n "$CNPG_CLUSTER_NAME" ]]; then
		probe_poolers
	fi
	probe_brokers
	probe_kafka_operators
}

if (( PROBE_CLUSTER == 1 )); then
	run_cluster_probe
fi

# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------

SLUG="$NAME"
if [[ ! "$SLUG" =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ ]]; then
	cat >&2 <<EOF
Error: invalid service name '$NAME'.

service_slug must be kebab-case: start with a lowercase letter, use only
lowercase letters, digits and single hyphens, and end with a letter or digit
(regex: ^[a-z]([a-z0-9-]*[a-z0-9])?\$). Example: orders-api.
EOF
	exit 1
fi
if (( ${#SLUG} > 63 )); then
	echo "Error: service slug '$SLUG' is ${#SLUG} bytes; Kubernetes DNS labels allow at most 63" >&2
	exit 1
fi

if [[ -n "$PROJECT_SLUG" && "$SLUG" == "$PROJECT_SLUG" ]]; then
	echo "Error: service slug '$SLUG' is the platform project slug; pick a different name" >&2
	exit 1
fi

while IFS= read -r _pkg; do
	[[ -n "$_pkg" ]] || continue
	_pkg_norm="$(printf '%s' "$_pkg" | tr '[:upper:]_' '[:lower:]-')"
	if [[ "$SLUG" == "$_pkg_norm" ]]; then
		echo "Error: service slug '$SLUG' collides with workspace package '$_pkg'" >&2
		exit 1
	fi
	if [[ "$_pkg_norm" == axum-cloudevents* ]]; then
		if [[ "$SLUG" == "$_pkg_norm" ]]; then
			echo "Error: service slug '$SLUG' collides with vendored crate '$_pkg'" >&2
			exit 1
		fi
	fi
	if [[ "$_pkg_norm" == "service-core" && "$SLUG" == "service-core" ]]; then
		echo "Error: service slug 'service-core' is reserved for the shared crate" >&2
		exit 1
	fi
done < <(workspace_packages)

DB_NAME="${SLUG//-/_}"
if [[ ! "$DB_NAME" =~ ^[a-z_][a-z0-9_]*$ ]] || (( ${#DB_NAME} > 63 )); then
	echo "Error: computed database name '$DB_NAME' is not PostgreSQL-safe (<=63 bytes, letters/digits/underscore)" >&2
	exit 1
fi
case "$DB_NAME" in
	app|postgres|template0|template1)
		echo "Error: computed database name '$DB_NAME' is reserved by PostgreSQL; choose another service name" >&2
		exit 1 ;;
esac

validate_kafka_name() {
	local flag="$1" value="$2" pattern="$3"
	if (( ${#value} > 249 )) || [[ ! "$value" =~ $pattern ]]; then
		echo "Error: $flag has an invalid value '$value'" >&2
		exit 2
	fi
}
if [[ -n "$KAFKA_TOPIC_OVERRIDE" ]]; then
	validate_kafka_name "--kafka-topic" "$KAFKA_TOPIC_OVERRIDE" '^[A-Za-z0-9][A-Za-z0-9._-]*$'
fi
if [[ -n "$KAFKA_PUBLISH_TOPIC_OVERRIDE" ]]; then
	validate_kafka_name "--kafka-publish-topic" "$KAFKA_PUBLISH_TOPIC_OVERRIDE" '^[A-Za-z0-9][A-Za-z0-9._-]*$'
fi
if [[ -n "$KAFKA_SOURCE_TOPIC_OVERRIDE" ]]; then
	validate_kafka_name "--kafka-source-topic" "$KAFKA_SOURCE_TOPIC_OVERRIDE" '^[A-Za-z0-9][A-Za-z0-9._-]*$'
fi
if [[ -n "$KAFKA_CONSUMER_GROUP_OVERRIDE" ]]; then
	validate_kafka_name "--kafka-consumer-group" "$KAFKA_CONSUMER_GROUP_OVERRIDE" '^[A-Za-z0-9][A-Za-z0-9._:-]*$'
fi
if [[ -n "$REPLICAS_OVERRIDE" && ! "$REPLICAS_OVERRIDE" =~ ^[1-9][0-9]*$ ]]; then
	echo "Error: --replicas must be a positive integer (got '$REPLICAS_OVERRIDE')" >&2
	exit 2
fi
if [[ -n "$SERVICE_ACCOUNT" ]]; then
	if (( ${#SERVICE_ACCOUNT} > 253 )) || [[ ! "$SERVICE_ACCOUNT" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]]; then
		echo "Error: --service-account must be a lowercase Kubernetes DNS name (got '$SERVICE_ACCOUNT')" >&2
		exit 2
	fi
fi

TARGET_DIR="$ROOT/services/$SLUG"
if [[ -e "$TARGET_DIR" && ! -d "$TARGET_DIR" ]]; then
	echo "Error: services/$SLUG exists and is not a directory" >&2
	exit 1
fi
TARGET_DIR_NONEMPTY=0
if [[ -d "$TARGET_DIR" ]] && [[ -n "$(ls -A "$TARGET_DIR" 2>/dev/null)" ]]; then
	TARGET_DIR_NONEMPTY=1
fi

# ---------------------------------------------------------------------------
# Effective options (detected defaults + explicit flags + safety forced-offs)
# ---------------------------------------------------------------------------

DATAFLOW_MODE=false
EVENT_TYPE=""
INGESTION_DIRECT=false
INCLUDE_REDIS=false
ENABLE_SERVICE_ACCOUNT=false
SERVICE_ACCOUNT_CLUSTER_WIDE=false

if [[ "$TEMPLATE_SUBFOLDER" == "dataflow-template" ]]; then
	DATAFLOW_MODE=true
	INCLUDE_POSTGRES=false
	INCLUDE_S3=false
	[[ "$APP_DATA_CLAIM" == true ]] && INCLUDE_S3=true
	[[ -n "$S3_SET" ]] && INCLUDE_S3="$S3_SET"
	KAFKA_PUBLISH=false
	ENABLE_FLAGGER=false
	KAFKA_SOURCE=false

	WORKLOAD_DEPLOYMENT=false
	[[ "$WORKLOAD" == "deployment" ]] && WORKLOAD_DEPLOYMENT=true

	if [[ -n "$KAFKA_BROKER_OVERRIDE" && ! "$KAFKA_BROKER_OVERRIDE" =~ ^[A-Za-z0-9._-]+:[0-9]+$ ]]; then
		echo "Error: --kafka-broker must be <host:port> (got '$KAFKA_BROKER_OVERRIDE')" >&2
		exit 1
	fi

	local_consumer=""
	if (( KAFKA_CONSUMER_SET == 1 )); then
		case "$KAFKA_CONSUMER" in
			direct|knative-source) local_consumer="$KAFKA_CONSUMER" ;;
			*) echo "Error: --kafka-consumer must be 'direct' or 'knative-source' (got '$KAFKA_CONSUMER')" >&2; exit 2 ;;
		esac
		if [[ -n "$KAFKA_SOURCE_SET" ]]; then
			if [[ "$KAFKA_SOURCE_SET" == true && "$local_consumer" != "knative-source" ]] ||
				[[ "$KAFKA_SOURCE_SET" == false && "$local_consumer" != "direct" ]]; then
				echo "Error: --kafka-consumer conflicts with --kafka-source/--no-kafka-source" >&2
				exit 2
			fi
		fi
	elif [[ -n "$KAFKA_SOURCE_SET" ]]; then
		if [[ "$KAFKA_SOURCE_SET" == true ]]; then local_consumer="knative-source"; else local_consumer="direct"; fi
	else
		local_consumer="direct"
	fi

	case "$local_consumer" in
		direct)
			INGESTION_DIRECT=true
			KAFKA_SOURCE=false
			;;
		knative-source)
			INGESTION_DIRECT=false
			KAFKA_SOURCE=true
			;;
	esac

	if [[ "$WORKLOAD_DEPLOYMENT" == true && "$KAFKA_SOURCE" == true ]]; then
		echo "Error: --kafka-consumer knative-source requires the Knative workload; Deployment mode cannot render a KafkaSource" >&2
		echo "Use --kafka-consumer direct (the default) for Deployment." >&2
		exit 1
	fi
	if [[ -z "$KAFKA_BROKER" ]]; then
		echo "Error: a dataflow service requires Kafka, but no broker was detected" >&2
		echo "Pass --kafka-broker <host:port> or set KAFKA_BROKER_URL." >&2
		exit 1
	fi

	if [[ ! "$TIMELY_WORKERS" =~ ^[1-9][0-9]*$ ]] || (( TIMELY_WORKERS > 128 )); then
		echo "Error: --timely-workers must be an integer between 1 and 128" >&2
		exit 1
	fi
	if [[ ! "$KNATIVE_MIN_SCALE" =~ ^[1-9][0-9]*$ ]]; then
		echo "Error: --knative-min-scale must be >= 1 for stateful Timely workers" >&2
		exit 1
	fi
	if [[ ! "$KNATIVE_MAX_SCALE" =~ ^[1-9][0-9]*$ ]]; then
		echo "Error: --knative-max-scale must be >= 1" >&2
		exit 1
	fi
	if (( KNATIVE_MAX_SCALE < KNATIVE_MIN_SCALE )); then
		echo "Error: --knative-max-scale must be >= --knative-min-scale" >&2
		exit 1
	fi

	KAFKA_TOPIC="${KAFKA_TOPIC_OVERRIDE:-${SLUG}-events}"
	KAFKA_CONSUMER_GROUP="${KAFKA_CONSUMER_GROUP_OVERRIDE:-${SLUG}-consumers}"
	KAFKA_SOURCE_TOPIC="${KAFKA_SOURCE_TOPIC_OVERRIDE:-$KAFKA_TOPIC}"
	if [[ ! "$KAFKA_TOPIC" =~ ^[^[:space:]]+$ ]]; then
		echo "Error: --kafka-topic must be a non-empty name without whitespace" >&2
		exit 1
	fi
	if [[ ! "$KAFKA_CONSUMER_GROUP" =~ ^[^[:space:]]+$ ]]; then
		echo "Error: --kafka-consumer-group must be a non-empty name without whitespace" >&2
		exit 1
	fi

	if [[ "$LAKEHOUSE" == true ]]; then
		if [[ "$APP_DATA_CLAIM" != true ]]; then
			echo "Error: --lakehouse requires the project-level S3 app-data claim" >&2
			echo "Enable feature_s3 in the platform project or pass --no-lakehouse." >&2
			exit 1
		fi
		if [[ -n "$S3_SET" && "$S3_SET" == false ]]; then
			echo "Error: --lakehouse cannot be combined with --no-s3 (Iceberg uses the project S3 claim)" >&2
			exit 1
		fi
		INCLUDE_S3=true
		if [[ ! "$GRAVITINO_URI" =~ ^https?:// ]]; then
			echo "Error: --gravitino-uri must be an http:// or https:// URL" >&2
			exit 1
		fi
		if [[ -n "$LAKEHOUSE_WAREHOUSE" && ! "$LAKEHOUSE_WAREHOUSE" =~ ^[A-Za-z][A-Za-z0-9+.-]*:// ]]; then
			echo "Error: --lakehouse-warehouse must be a URI (e.g. s3://bucket/warehouse)" >&2
			exit 1
		fi
	fi
	LAKEHOUSE_WAREHOUSE="${LAKEHOUSE_WAREHOUSE:-s3://${PROJECT_SLUG}-app-data/warehouse}"

	EVENT_TYPE="$(python3 - "$SLUG" <<'PYEVENT'
import re
import sys
parts = re.split(r"[-_]+", sys.argv[1])
name = "".join(part[:1].upper() + part[1:] for part in parts if part)
if not name or name[0].isdigit():
    name = "Dataflow" + name
print(name + "Event")
PYEVENT
)"
else
	INCLUDE_REDIS=false
	[[ "$REDIS_PRESENT" == true ]] && INCLUDE_REDIS=true
	[[ -n "$REDIS_SET" ]] && INCLUDE_REDIS="$REDIS_SET"

	INCLUDE_POSTGRES=false
	[[ "$PG_CLUSTER_PRESENT" == true ]] && INCLUDE_POSTGRES=true
	[[ -n "$POSTGRES_SET" ]] && INCLUDE_POSTGRES="$POSTGRES_SET"

	INCLUDE_S3=false
	[[ "$APP_DATA_CLAIM" == true ]] && INCLUDE_S3=true
	[[ -n "$S3_SET" ]] && INCLUDE_S3="$S3_SET"

	KAFKA_PUBLISH=false
	[[ -n "$KAFKA_PUBLISH_SET" ]] && KAFKA_PUBLISH="$KAFKA_PUBLISH_SET"
	KAFKA_SOURCE=false
	[[ -n "$KAFKA_SOURCE_SET" ]] && KAFKA_SOURCE="$KAFKA_SOURCE_SET"
	ENABLE_FLAGGER=false
	[[ -n "$FLAGGER_SET" ]] && ENABLE_FLAGGER="$FLAGGER_SET"
	ENABLE_SERVICE_ACCOUNT=false
	[[ -n "$SERVICE_ACCOUNT_SET" ]] && ENABLE_SERVICE_ACCOUNT="$SERVICE_ACCOUNT_SET"
	SERVICE_ACCOUNT_CLUSTER_WIDE=false
	[[ -n "$SERVICE_ACCOUNT_CLUSTER_WIDE_SET" ]] && SERVICE_ACCOUNT_CLUSTER_WIDE="$SERVICE_ACCOUNT_CLUSTER_WIDE_SET"

	WORKLOAD_DEPLOYMENT=false
	[[ "$WORKLOAD" == "deployment" ]] && WORKLOAD_DEPLOYMENT=true

	if [[ -n "$KAFKA_BROKER_OVERRIDE" && ! "$KAFKA_BROKER_OVERRIDE" =~ ^[A-Za-z0-9._-]+:[0-9]+$ ]]; then
		echo "Error: --kafka-broker must be <host:port> (got '$KAFKA_BROKER_OVERRIDE')" >&2
		exit 1
	fi

	if [[ "$INCLUDE_REDIS" == true && "$REDIS_PRESENT" != true ]]; then
		echo "Error: --redis requested but no project-level Redis was detected" >&2
		echo "Enable feature_redis in the platform project or pass --no-redis." >&2
		exit 1
	fi
	if [[ "$INCLUDE_POSTGRES" == true && "$PG_CLUSTER_PRESENT" != true ]]; then
		echo "Error: --postgres requested but no CloudNativePG Cluster was detected" >&2
		echo "Enable feature_postgres in the platform project or pass --no-postgres." >&2
		exit 1
	fi
	if [[ "$INCLUDE_POSTGRES" == true && "$CNPG_OPERATOR" != true ]]; then
		echo "Error: --postgres requested but the CNPG operator manifests were not detected" >&2
		exit 1
	fi
	if [[ "$INCLUDE_S3" == true && "$APP_DATA_CLAIM" != true ]]; then
		echo "Error: --s3 requested but the project-level app-data claim was not detected" >&2
		echo "Enable feature_s3 in the platform project or pass --no-s3." >&2
		exit 1
	fi
	if [[ "$KAFKA_PUBLISH" == true || "$KAFKA_SOURCE" == true ]]; then
		if [[ -z "$KAFKA_BROKER" ]]; then
			echo "Error: Kafka was requested but no broker was detected" >&2
			echo "Pass --kafka-broker <host:port> or set KAFKA_BROKER_URL." >&2
			exit 1
		fi
	fi
	if [[ "$WORKLOAD_DEPLOYMENT" == true && "$KAFKA_SOURCE" == true ]]; then
		KAFKA_SOURCE=false
		warn "kafka_source forced off: a KafkaSource sink is Knative-only and the pinned chart rejects a Deployment sink"
	fi
	if [[ "$WORKLOAD_DEPLOYMENT" == true && "$ENABLE_FLAGGER" == true ]]; then
		ENABLE_FLAGGER=false
		warn "enable_flagger forced off: Flagger canary promotion is Knative-only in this template"
	fi
	if [[ "$ENABLE_FLAGGER" == true && "$FLAGGER_OPERATOR" != true ]]; then
		echo "Error: --enable-flagger requested but no Flagger operator manifests were detected" >&2
		echo "Enable feature_flagger in the platform project or pass --no-flagger." >&2
		exit 1
	fi
	if [[ "$SERVICE_ACCOUNT_CLUSTER_WIDE" == true && "$ENABLE_SERVICE_ACCOUNT" != true ]]; then
		echo "Error: --service-account-cluster-wide requires --enable-service-account" >&2
		exit 1
	fi

	KAFKA_TOPIC="${KAFKA_TOPIC_OVERRIDE:-${SLUG}-events}"
	KAFKA_CONSUMER_GROUP="${KAFKA_CONSUMER_GROUP_OVERRIDE:-${SLUG}-consumers}"
	KAFKA_SOURCE_TOPIC="${KAFKA_SOURCE_TOPIC_OVERRIDE:-$KAFKA_TOPIC}"
fi

trim_value() {
	printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

normalize_csv() {
	local raw="$1" out="" item
	local -a items=()
	if [[ -n "$raw" ]]; then
		IFS=',' read -r -a items <<< "$raw"
	fi
	for item in "${items[@]}"; do
		item="$(trim_value "$item")"
		[[ -n "$item" ]] || continue
		out="${out:+$out,}$item"
	done
	printf '%s' "$out"
}

SERVICE_ACCOUNT_API_GROUP="$(trim_value "$SERVICE_ACCOUNT_API_GROUP")"
SERVICE_ACCOUNT_RESOURCES="$(normalize_csv "$SERVICE_ACCOUNT_RESOURCES")"
SERVICE_ACCOUNT_VERBS="$(normalize_csv "$SERVICE_ACCOUNT_VERBS")"
if [[ -n "$SERVICE_ACCOUNT_API_GROUP" && ! "$SERVICE_ACCOUNT_API_GROUP" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]]; then
	echo "Error: --service-account-api-group must be a Kubernetes API group (got '$SERVICE_ACCOUNT_API_GROUP')" >&2
	exit 1
fi
validate_csv_items() {
	local raw="$1" pattern="$2" label="$3" item
	local -a items=()
	if [[ -n "$raw" ]]; then
		IFS=',' read -r -a items <<< "$raw"
	fi
	for item in "${items[@]}"; do
		[[ -n "$item" ]] || continue
		if [[ ! "$item" =~ $pattern ]]; then
			echo "Error: invalid service-account $label '$item' (comma-separated values required)" >&2
			exit 1
		fi
	done
}
if [[ "$ENABLE_SERVICE_ACCOUNT" == true ]]; then
	if [[ -z "$SERVICE_ACCOUNT_RESOURCES" ]]; then
		echo "Error: --service-account-resources must name at least one resource" >&2
		exit 1
	fi
	if [[ -z "$SERVICE_ACCOUNT_VERBS" ]]; then
		echo "Error: --service-account-verbs must name at least one verb" >&2
		exit 1
	fi
	validate_csv_items "$SERVICE_ACCOUNT_RESOURCES" '^[a-z0-9]([a-z0-9./-]*[a-z0-9])?$' resource
	validate_csv_items "$SERVICE_ACCOUNT_VERBS" '^[a-z]+$' verb
	if (( ${#SLUG} + 3 > 63 )); then
		echo "Error: service slug '$SLUG' is too long for a service-scoped ServiceAccount name (${#SLUG} + '-sa' exceeds 63)" >&2
		exit 1
	fi
fi

if [[ "$WORKLOAD_DEPLOYMENT" != true && -n "$REPLICAS_OVERRIDE" ]]; then
	warn "replicas forced off: --replicas applies to Deployment workloads only"
	REPLICAS_OVERRIDE=""
fi
if [[ "$WORKLOAD_DEPLOYMENT" != true && "$DISABLE_PDB" == 1 ]]; then
	warn "disable-pdb ignored: PodDisruptionBudgets are rendered for Deployment workloads only"
	DISABLE_PDB=0
fi

if [[ "$WORKLOAD_DEPLOYMENT" == true && "$REPLICAS_OVERRIDE" == "1" && "$DISABLE_PDB" != 1 ]]; then
	warn "pdb_enabled forced off: --replicas 1 would render a blocking minAvailable: 1 PodDisruptionBudget"
	DISABLE_PDB=1
fi

PDB_ENABLED=true
[[ "$DISABLE_PDB" == 1 ]] && PDB_ENABLED=false
KAFKA_TOPIC="${KAFKA_TOPIC_OVERRIDE:-${SLUG}-events}"
KAFKA_PUBLISH_TOPIC="${KAFKA_PUBLISH_TOPIC_OVERRIDE:-$KAFKA_TOPIC}"
KAFKA_CONSUMER_GROUP="${KAFKA_CONSUMER_GROUP_OVERRIDE:-${SLUG}-consumers}"
KAFKA_SOURCE_TOPIC="${KAFKA_SOURCE_TOPIC_OVERRIDE:-$KAFKA_TOPIC}"

# Chart/source key convention: lowercased, dots and underscores become dashes.
sanitize_kafka_key() {
	local key="${1,,}"
	key="${key//./-}"
	key="${key//_/-}"
	printf '%s' "$key"
}

kafka_topic_exists() {
	local topic="$1" key found=""
	key="$(sanitize_kafka_key "$topic")"
	found="$(yq_get "select(.kind == \"HelmRelease\") | .spec.values.kafka.sources.\"$key\"" "$BASE_HR")"
	if [[ -z "$found" ]]; then
		found="$(yq_get "select(.kind == \"HelmRelease\") | .spec.values.kafka.topics.\"$key\"" "$BASE_HR")"
	fi
	[[ -n "$found" ]]
}

EFFECTIVE_TOPICS=()
if [[ "$DATAFLOW_MODE" == true ]]; then
	EFFECTIVE_TOPICS+=("$KAFKA_TOPIC")
elif [[ "$KAFKA_PUBLISH" == true ]]; then
	EFFECTIVE_TOPICS+=("$KAFKA_PUBLISH_TOPIC")
fi
if [[ "$KAFKA_SOURCE" == true ]]; then
	_source_topic_seen=false
	if (( ${#EFFECTIVE_TOPICS[@]} > 0 )); then
		for _topic in "${EFFECTIVE_TOPICS[@]}"; do
			[[ "$_topic" == "$KAFKA_SOURCE_TOPIC" ]] && _source_topic_seen=true
		done
		unset _topic
	fi
	[[ "$_source_topic_seen" == true ]] || EFFECTIVE_TOPICS+=("$KAFKA_SOURCE_TOPIC")
fi
unset _source_topic_seen

# ---------------------------------------------------------------------------
# Resource-name collision guard
#
# Flux reconciles these overlays with prune enabled. If a new service declares
# a resource with the same name as an existing resource, Kustomize/Flux can
# replace or prune the old object (for example another service's ServiceAccount
# or RBAC). Detect collisions against the manifests in this repository before
# generating anything; --force is required to proceed deliberately.
# ---------------------------------------------------------------------------

declare -A PLANNED_NAMES=()
declare -A PLANNED_SCOPES=()
declare -A COLLISION_SEEN=()
COLLISION_LINES=()

planned_add() {
	local name="$1" description="$2" scope="${3:-app}"
	[[ -n "$name" ]] || return 0
	if [[ -z "${PLANNED_NAMES[$name]+x}" ]]; then
		PLANNED_NAMES["$name"]="$description"
	fi
	local scopes="${PLANNED_SCOPES[$name]:-}"
	case ",$scopes," in
		*",$scope,"*) ;;
		*) PLANNED_SCOPES["$name"]="${scopes:+$scopes,}$scope" ;;
	esac
}

# Match the chart's `trunc 63 | trimSuffix "-"` resource-name limit.
chart_truncate() {
	local value="$1"
	if (( ${#value} > 63 )); then
		value="${value:0:63}"
		value="${value%-}"
	fi
	printf '%s' "$value"
}

# Match `ksvc.kafkaTopicName` (lowercase, underscores to dashes, then trunc).
chart_topic_name() {
	local value="${1,,}"
	value="${value//_/-}"
	chart_truncate "$value"
}

# Names the service template or the chart-owned resources derive from the slug.
# Chart resources are prefixed with fullnameOverride (= the slug) and truncated
# to 63 characters by the pinned ksvc chart. Scope app resources to the app
# target namespaces so names reused by observability/infra namespaces do not
# cause false positives; namespace-less base manifests may be transformed into
# any target namespace and are always considered.
planned_add "$SLUG" "workload/HelmRelease/Database resources" app
if [[ "$IMAGE_UPDATES" == true ]]; then
	planned_add "${PROJECT_SLUG}-${SLUG}" "Flux ImageRepository/ImagePolicy" flux
	planned_add "${PROJECT_SLUG}-${SLUG}-release" "Flux release ImagePolicy" flux
fi
if [[ "$DATAFLOW_MODE" == true ]]; then
	planned_add "$(chart_topic_name "$KAFKA_TOPIC")" "Kafka topic" app
else
	if [[ "$KAFKA_PUBLISH" == true ]]; then
		planned_add "$(chart_topic_name "$KAFKA_PUBLISH_TOPIC")" "Kafka topic" app
	fi
	if [[ "$KAFKA_SOURCE" == true ]]; then
		planned_add "$(chart_topic_name "$KAFKA_SOURCE_TOPIC")" "Kafka topic" app
	fi
fi
if [[ "$KAFKA_SOURCE" == true && "$WORKLOAD_DEPLOYMENT" != true ]]; then
	_kafka_source_key="$(sanitize_kafka_key "$KAFKA_SOURCE_TOPIC")"
	planned_add "$(chart_truncate "${SLUG}-${_kafka_source_key}-kafka-source")" "KafkaSource" app
	planned_add "$(chart_truncate "${SLUG}-${_kafka_source_key}-dlq")" "KafkaSource DLQ Service" app
	planned_add "$(chart_truncate "${SLUG}-${_kafka_source_key}-trigger")" "Kafka Trigger" app
	planned_add "$(chart_truncate "${SLUG}-${_kafka_source_key}-trigger-dlq")" "Kafka Trigger DLQ Service" app
	unset _kafka_source_key
fi

planned_scope_matches() {
	local name="$1" ns="$2" scopes=",${PLANNED_SCOPES[$name]:-app},"
	# Namespace-less base manifests can be transformed into any target namespace.
	[[ -z "$ns" ]] && return 0
	if [[ "$scopes" == *",app,"* ]]; then
		[[ "$ns" == "$NS_DEV" || "$ns" == "$NS_STAGING" || "$ns" == "$NS_PROD" ]] && return 0
	fi
	if [[ "$scopes" == *",flux,"* ]]; then
		[[ "$ns" == "flux-system" ]] && return 0
	fi
	return 1
}

add_collision() {
	local key="$1" line="$2"
	[[ -n "${COLLISION_SEEN[$key]+x}" ]] && return 0
	COLLISION_SEEN["$key"]=1
	COLLISION_LINES+=("$line")
}

if (( TARGET_DIR_NONEMPTY == 1 )); then
	add_collision "target-dir:${SLUG}" "services/${SLUG}/: directory already contains service manifests (would be overwritten)"
fi

# Collect YAML manifests from the generated project's deploy trees. Skip the
# Helm chart sources/templates (not plain Kubernetes manifests), example files,
# and SOPS-encrypted manifests (which cannot be parsed without the key).
# Unparseable manifests are skipped with a warning rather than silently.
scan_manifest_file() {
	local file="$1"
	local rel="${file#"$ROOT"/}"
	local parsed api kind ns name line err_file
	err_file="$(mktemp "${TMPDIR:-/tmp}/add-service-scan.XXXXXX")"
	if ! parsed="$(yq e -r 'select(.kind != null and (.metadata.name? // "") != "") | [.apiVersion, .kind, (.metadata.namespace // ""), .metadata.name] | join("|")' "$file" 2>"$err_file")"; then
		warn "unable to parse manifest ${rel}; skipping collision check for it: $(tr '\n' ' ' < "$err_file")"
		rm -f "$err_file"
		return 0
	fi
	rm -f "$err_file"
	while IFS='|' read -r api kind ns name; do
		[[ -n "$name" ]] || continue
		if [[ -n "${PLANNED_NAMES[$name]+x}" ]] && planned_scope_matches "$name" "$ns"; then
			line="$rel: ${kind} ${ns:+${ns}/}${name} (collides with new ${PLANNED_NAMES[$name]})"
			add_collision "$file|$api|$kind|$ns|$name" "$line"
		fi
	done <<<"$parsed"
}

COLLISION_SCAN_ROOTS=("$ROOT/deploy")
for _deploy_dir in "$ROOT"/services/*/deploy; do
	[[ -d "$_deploy_dir" ]] && COLLISION_SCAN_ROOTS+=("$_deploy_dir")
done
if [[ -d "${COLLISION_SCAN_ROOTS[0]}" ]]; then
	while IFS= read -r -d '' _manifest; do
		scan_manifest_file "$_manifest"
	done < <(find "${COLLISION_SCAN_ROOTS[@]}" -type f \( -name '*.yaml' -o -name '*.yml' \) \
		! -path '*/chart/*' ! -path '*/templates/*' ! -name '*.example' \
		! -name '*.sops.yaml' -print0 2>/dev/null | sort -z)
fi

if (( ${#COLLISION_LINES[@]} > 0 )); then
	if (( FORCE == 1 )); then
		warn "resource-name collision(s) detected for '${SLUG}'; --force continues and existing resources may be pruned:"
		for _line in "${COLLISION_LINES[@]}"; do
			echo "  - $_line" >&2
		done
	else
		{
			echo "Error: refusing to generate service '${SLUG}': resource-name collision(s) detected."
			echo
			echo "The new service would use names that already belong to existing resources:"
			for _line in "${COLLISION_LINES[@]}"; do
				echo "  - $_line"
			done
			echo
			echo "Flux/Kustomize pruning can delete or overwrite those resources when this service is applied."
			echo "Choose a different --name (generated names are service-scoped to the slug), or re-run with --force to proceed deliberately."
		} >&2
		exit 1
	fi
fi

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

_emit_repo=0
_emit_default=0
_emit_override=0
_emit_cluster=0
_emit_explicit=0

emit() {
	local key="$1" value="$2" source="$3"
	case "$source" in
		repo) _emit_repo=$((_emit_repo + 1)) ;;
		default|detected-default) _emit_default=$((_emit_default + 1)) ;;
		override) _emit_override=$((_emit_override + 1)) ;;
		cluster) _emit_cluster=$((_emit_cluster + 1)) ;;
		*) _emit_explicit=$((_emit_explicit + 1)) ;;
	esac
	printf '%-30s = %-58s [%s]\n' "$key" "$value" "$source"
}

if (( PROBE_CLUSTER == 1 )); then
	echo "add-service detection (repository manifests + opt-in read-only cluster probe)"
else
	echo "add-service detection (repository manifests only; no cluster access)"
fi
echo "Project root: $ROOT"
echo

echo "== Repository facts =="
emit project_slug "$PROJECT_SLUG" "repo"
emit image_registry "$IMAGE_REGISTRY" "repo"
emit github_org "$GITHUB_ORG" "repo"
emit image_repository "$IMAGE_REPO" "repo"
emit target_namespace_dev "$NS_DEV" "repo"
emit target_namespace_staging "$NS_STAGING" "repo"
emit target_namespace_prod "$NS_PROD" "repo"
emit pg_cluster "$PG_CLUSTER" "$PG_CLUSTER_SRC"
emit pg_app_secret "$PG_APP_SECRET" "$PG_APP_SECRET_SRC"
emit pg_ca_secret "$PG_CA_SECRET" "$PG_CA_SECRET_SRC"
emit pg_pooler_host "${PG_POOLER_HOST:-<none>}" "$PG_POOLER_SRC"
emit redis_url "$REDIS_URL" "$REDIS_SRC"
emit redis_present "$REDIS_PRESENT" "repo"
emit otel_endpoint "$OTEL_ENDPOINT" "$OTEL_SRC"
emit kafka_bootstrap_servers "${KAFKA_DEV:-<none>}" "$KAFKA_DEV_SRC"
emit kafka_bootstrap_servers_staging "${KAFKA_STAGING:-<none>}" "$KAFKA_STAGING_SRC"
emit kafka_bootstrap_servers_prod "${KAFKA_PROD:-<none>}" "$KAFKA_PROD_SRC"
emit canary_success_rate_threshold "$CANARY_SUCCESS_RATE_THRESHOLD" "$CANARY_SUCCESS_RATE_SRC"
emit canary_latency_threshold_ms "$CANARY_LATENCY_THRESHOLD_MS" "$CANARY_LATENCY_SRC"
emit template_repo_url "$TEMPLATE_REPO_URL" "$TEMPLATE_URL_SRC"
emit template_ref "$TEMPLATE_REF" "$TEMPLATE_REF_SRC"
echo

echo "== Detected capabilities =="
emit cnpg_operator "$CNPG_OPERATOR" "repo"
emit postgres_cluster_present "$PG_CLUSTER_PRESENT" "repo"
emit postgres_pooler_present "$([[ -f "$PG_POOLER_FILE" ]] && echo true || echo false)" "repo"
emit app_data_claim_present "$APP_DATA_CLAIM" "repo"
emit s3_storage_class "$S3_STORAGE_CLASS" "$S3_SOURCE"
emit kafka_source_present "$KAFKA_SOURCE_PRESENT" "repo"
emit image_updates_enabled "$IMAGE_UPDATES" "repo"
emit flagger_operator_present "$FLAGGER_OPERATOR" "repo"
echo

if (( PROBE_CLUSTER == 1 )); then
	echo "== Cluster probe (opt-in, read-only) =="
	emit cnpg_cluster "${CNPG_CLUSTER_NAME:-<none>}" "$CNPG_CLUSTER_SRC"
	emit cnpg_cluster_namespace "${CNPG_CLUSTER_NS:-<none>}" "$CNPG_CLUSTER_SRC"
	emit cnpg_cluster_ready_instances "${CNPG_CLUSTER_READY:-<unknown>}" "$CNPG_CLUSTER_SRC"
	emit cnpg_database_crd "$CNPG_DATABASE_CRD" "$CNPG_API_SRC"
	emit cnpg_pooler "${CNPG_POOLER_NAME:-<none>}" "$CNPG_POOLER_SRC"
	emit kafka_broker_cluster "${KAFKA_CLUSTER_BROKER:-<none>}" "$KAFKA_CLUSTER_SRC"
	emit kafka_operator "$KAFKA_OPERATOR" "$KAFKA_OPERATOR_SRC"
	emit redpanda_cluster "$REDPANDA_CLUSTER" "$REDPANDA_SRC"
	emit strimzi_kafka_cluster "$STRIMZI_KAFKA" "$STRIMZI_SRC"
	echo "redis/s3/otel: repository detection only (never probed)"
	echo
fi

echo "== Service defaults =="
emit template_subfolder "$TEMPLATE_SUBFOLDER" "cli"
emit service_slug "$SLUG" "cli"
if [[ "$DATAFLOW_MODE" == true ]]; then
	emit event_type "$EVENT_TYPE" "derived"
	emit workload_deployment "$WORKLOAD_DEPLOYMENT" "cli"
	emit ingestion_direct "$INGESTION_DIRECT" "cli"
	emit kafka_source "$KAFKA_SOURCE" "cli"
	emit include_s3 "$INCLUDE_S3" "$([[ -n "$S3_SET" ]] && echo cli || echo detected-default)"
	emit lakehouse "$LAKEHOUSE" "$([[ -n "$LAKEHOUSE_SET" ]] && echo cli || echo default)"
	emit enable_image_updates "$IMAGE_UPDATES" "repo"
	emit kafka_topic "$KAFKA_TOPIC" "$([[ -n "$KAFKA_TOPIC_OVERRIDE" ]] && echo cli || echo derived)"
	emit kafka_consumer_group "$KAFKA_CONSUMER_GROUP" "$([[ -n "$KAFKA_CONSUMER_GROUP_OVERRIDE" ]] && echo cli || echo derived)"
	emit timely_workers "$TIMELY_WORKERS" "cli/default"
	emit knative_min_scale "$KNATIVE_MIN_SCALE" "cli/default"
	emit knative_max_scale "$KNATIVE_MAX_SCALE" "cli/default"
	emit gravitino_uri "$GRAVITINO_URI" "cli/default"
	emit lakehouse_warehouse "$LAKEHOUSE_WAREHOUSE" "cli/default"
else
	emit generation_profile "$GENERATION_PROFILE" "$GENERATION_PROFILE_SRC"
	emit db_name "$DB_NAME" "derived"
	emit workload_deployment "$WORKLOAD_DEPLOYMENT" "cli"
	emit workload_strategy_type "$WORKLOAD_STRATEGY" "$([[ -n "$WORKLOAD_STRATEGY_SET" ]] && echo cli || echo default)"
	emit workload_pdb_enabled "$PDB_ENABLED" "$([[ -n "$PDB_SET" ]] && echo cli || echo default)"
	emit include_redis "$INCLUDE_REDIS" "$([[ -n "$REDIS_SET" ]] && echo cli || echo detected-default)"
	emit include_postgres "$INCLUDE_POSTGRES" "$([[ -n "$POSTGRES_SET" ]] && echo cli || echo detected-default)"
	emit include_s3 "$INCLUDE_S3" "$([[ -n "$S3_SET" ]] && echo cli || echo detected-default)"
	emit kafka_publish "$KAFKA_PUBLISH" "$([[ -n "$KAFKA_PUBLISH_SET" ]] && echo cli || echo default)"
	emit kafka_source "$KAFKA_SOURCE" "$([[ -n "$KAFKA_SOURCE_SET" ]] && echo cli || echo default)"
	emit enable_flagger "$ENABLE_FLAGGER" "$([[ -n "$FLAGGER_SET" ]] && echo cli || echo default)"
	emit enable_service_account "$ENABLE_SERVICE_ACCOUNT" "$([[ -n "$SERVICE_ACCOUNT_SET" ]] && echo cli || echo default)"
	emit service_account_cluster_wide "$SERVICE_ACCOUNT_CLUSTER_WIDE" "$([[ -n "$SERVICE_ACCOUNT_CLUSTER_WIDE_SET" ]] && echo cli || echo default)"
	emit service_account_api_group "${SERVICE_ACCOUNT_API_GROUP:-<core>}" "config"
	emit service_account_resources "$SERVICE_ACCOUNT_RESOURCES" "config"
	emit service_account_verbs "$SERVICE_ACCOUNT_VERBS" "config"
	emit enable_image_updates "$IMAGE_UPDATES" "repo"
	emit kafka_topic "$KAFKA_TOPIC" "$([[ -n "$KAFKA_TOPIC_OVERRIDE" ]] && echo cli || echo derived)"
	emit kafka_publish_topic "$KAFKA_PUBLISH_TOPIC" "$([[ -n "$KAFKA_PUBLISH_TOPIC_OVERRIDE" ]] && echo cli || echo derived)"
	emit kafka_consumer_group "$KAFKA_CONSUMER_GROUP" "$([[ -n "$KAFKA_CONSUMER_GROUP_OVERRIDE" ]] && echo cli || echo derived)"
	emit kafka_source_topic "$KAFKA_SOURCE_TOPIC" "$([[ -n "$KAFKA_SOURCE_TOPIC_OVERRIDE" ]] && echo cli || echo derived)"
	emit replicas "${REPLICAS_OVERRIDE:-<per-env defaults>}" "$([[ -n "$REPLICAS_OVERRIDE" ]] && echo cli || echo default)"
	if [[ "$DISABLE_PDB_CLI" == 1 ]]; then
		_pdb_src="cli"
	elif [[ "$PDB_ENABLED" == false && "$WORKLOAD_DEPLOYMENT" == true && "$REPLICAS_OVERRIDE" == "1" ]]; then
		_pdb_src="derived"
	else
		_pdb_src="default"
	fi
	emit pdb_enabled "$PDB_ENABLED" "$_pdb_src"
	unset _pdb_src
	emit service_account "${SERVICE_ACCOUNT:-<none>}" "$([[ -n "$SERVICE_ACCOUNT" ]] && echo cli || echo default)"
fi
echo

echo "== Provenance summary =="
if (( PROBE_CLUSTER == 1 )); then
	printf 'repo=%d defaulted=%d override=%d cluster=%d cli/derived=%d\n' \
		"$_emit_repo" "$_emit_default" "$_emit_override" "$_emit_cluster" "$_emit_explicit"
else
	printf 'repo=%d defaulted=%d override=%d cli/derived=%d\n' \
		"$_emit_repo" "$_emit_default" "$_emit_override" "$_emit_explicit"
fi
echo

echo "== Template ref =="
emit template_ref_kind "$REF_KIND" "derived"
emit cargo_generate_ref_flag "$REF_FLAG $TEMPLATE_REF" "derived"
echo

echo "== Resource collision check =="
if (( ${#COLLISION_LINES[@]} == 0 )); then
	echo "No resource-name collisions detected for '$SLUG'."
else
	echo "Collision(s) detected for '$SLUG' (continuing because --force was passed):"
	for _line in "${COLLISION_LINES[@]}"; do
		echo "  - $_line"
	done
fi
echo

echo "== Planned cargo-generate command =="
if [[ -d "$TEMPLATE_REPO_URL" ]]; then
	printf 'cargo generate --path %q %s' "$TEMPLATE_REPO_URL" "$TEMPLATE_SUBFOLDER"
else
	printf 'cargo generate --git %q %s' "$TEMPLATE_REPO_URL" "$TEMPLATE_SUBFOLDER"
fi
printf ' --name %q --init --values-file %q --destination %q %s %q\n' \
	"$SLUG" "/tmp/${SLUG}-service-values.toml" "services/$SLUG" "$REF_FLAG" "$TEMPLATE_REF"
echo

echo "== Generation inputs snapshot =="
echo "services/$SLUG/.cargo-generate/values.toml (written after a successful render)"
echo "  template: $TEMPLATE_REPO_URL ($TEMPLATE_REF)"
if [[ -f "$ROOT/.cargo-generate/values.toml" ]]; then
	echo "  version:  $(toml_section_value "$ROOT/.cargo-generate/values.toml" template version)"
else
	echo "  version:  unknown (project has no .cargo-generate/values.toml)"
fi
echo

echo "== Planned registration edits =="
if (( ${#ACTIVE_ENVS[@]} > 0 )); then
	for _env in "${ACTIVE_ENVS[@]}"; do
		_overlay="$OVERLAYS/$_env/kustomization.yaml"
		_line="  - ../../../services/$SLUG/deploy/overlays/$_env"
		if [[ ! -f "$_overlay" ]]; then
			continue
		fi
		if grep -qF "services/$SLUG/deploy/overlays/$_env" "$_overlay"; then
			echo "$_overlay: already registered ($_line)"
		else
			echo "$_overlay: resources += $_line"
		fi
	done
fi
if [[ "$IMAGE_UPDATES" == true ]] && (( ${#ACTIVE_ENVS[@]} > 0 )); then
	for _env in "${ACTIVE_ENVS[@]}"; do
		if [[ -f "$ROOT/deploy/flux/config/$_env/kustomization.yaml" ]]; then
			echo "deploy/flux/config/$_env/kustomization.yaml: add ImageRepository/ImagePolicy for ${PROJECT_SLUG}-${SLUG} (image updates enabled)"
		fi
	done
fi
echo

echo "== Kafka topic next step =="
if [[ "${#EFFECTIVE_TOPICS[@]}" -eq 0 ]]; then
	echo "Kafka is disabled for this service; no topic needs to be created."
else
	for _topic in "${EFFECTIVE_TOPICS[@]}"; do
		if kafka_topic_exists "$_topic"; then
			echo "Topic '$_topic' already appears in the local manifests; review partitioning/retention before reuse."
		elif [[ -n "$KAFKA_BROKER" ]]; then
			cat <<EOF
Topic '$_topic' was not found in the local manifests. The broker may not
auto-create topics; create it explicitly, for example:
  kafka-topics --bootstrap-server $KAFKA_BROKER --create \\
    --topic $_topic --partitions 3 --replication-factor 1
EOF
		else
			echo "No Kafka broker detected; set --kafka-broker before creating the topic '$_topic'."
		fi
	done
	unset _topic
fi
echo

# write_service_values_snapshot <target-dir> <values-file> <slug>
#
# Records the service's cargo-generate inputs (including the `--name` that
# decides its crate name) so `make template-update NAME=<slug>` can re-render
# and three-way merge the service template later. The template version is copied
# from the project-level snapshot; projects generated before snapshots existed
# get no version and the update helper falls back to a two-way report.
write_service_values_snapshot() {
	local target_dir="$1" values_file="$2" slug="$3"
	local root_snapshot="$ROOT/.cargo-generate/values.toml"
	local version
	version="$(toml_section_value "$root_snapshot" template version)"

	mkdir -p "$target_dir/.cargo-generate"
	{
		printf '%s\n' \
			"# Inputs used to generate this service (cargo-generate)." \
			"#" \
			"# \`make template-update NAME=${slug}\` re-renders the service template" \
			"# with these values and three-way merges the result into this directory." \
			"" \
			"[template]"
		if [[ -n "$version" ]]; then
			printf 'version = "%s"\n' "$(toml_q "$version")"
		fi
		if [[ "$TEMPLATE_SUBFOLDER" != "service-template" ]]; then
			printf 'subfolder = "%s"\n' "$(toml_q "$TEMPLATE_SUBFOLDER")"
		fi
		printf 'name = "%s"\n\n' "$(toml_q "$slug")"
		cat "$values_file"
	} >"$target_dir/.cargo-generate/values.toml"
}

generate_and_register() {
	local values_file overlay config line env file path
	values_file="$(mktemp "/tmp/${SLUG}-service-values-XXXXXX.toml")"
	trap 'rm -f "${values_file:-}"' EXIT

	{
		printf '[values]\n'
		if [[ "$DATAFLOW_MODE" == true ]]; then
			toml_str service_slug "$SLUG"
			toml_str event_type "$EVENT_TYPE"
			toml_str project_slug "$PROJECT_SLUG"
			toml_str image_registry "$IMAGE_REGISTRY"
			toml_str github_org "$GITHUB_ORG"
			printf 'env_local = %s\n' "$ENV_LOCAL"
			printf 'env_dev = %s\n' "$ENV_DEV"
			printf 'env_staging = %s\n' "$ENV_STAGING"
			printf 'env_prod = %s\n' "$ENV_PROD"
			printf 'workload_deployment = %s\n' "$WORKLOAD_DEPLOYMENT"
			printf 'ingestion_direct = %s\n' "$INGESTION_DIRECT"
			printf 'kafka_source = %s\n' "$KAFKA_SOURCE"
			printf 'include_s3 = %s\n' "$INCLUDE_S3"
			printf 'lakehouse = %s\n' "$LAKEHOUSE"
			printf 'enable_image_updates = %s\n' "$IMAGE_UPDATES"
			toml_str target_namespace_dev "$NS_DEV"
			if [[ "$ENV_STAGING" == "true" ]]; then
				toml_str target_namespace_staging "$NS_STAGING"
			fi
			if [[ "$ENV_PROD" == "true" ]]; then
				toml_str target_namespace_prod "$NS_PROD"
			fi
			toml_str redis_url "$REDIS_URL"
			toml_str otel_endpoint "$OTEL_ENDPOINT"
			toml_str kafka_bootstrap_servers "${KAFKA_DEV:-kafka.kafka.svc.cluster.local:9092}"
			if [[ "$ENV_STAGING" == "true" ]]; then
				toml_str kafka_bootstrap_servers_staging "${KAFKA_STAGING:-kafka.staging.svc.cluster.local:9092}"
			fi
			if [[ "$ENV_PROD" == "true" ]]; then
				toml_str kafka_bootstrap_servers_prod "${KAFKA_PROD:-kafka.prod.svc.cluster.local:9092}"
			fi
			toml_str kafka_topic "$KAFKA_TOPIC"
			toml_str kafka_consumer_group "$KAFKA_CONSUMER_GROUP"
			toml_str timely_workers "$TIMELY_WORKERS"
			toml_str knative_min_scale "$KNATIVE_MIN_SCALE"
			toml_str knative_max_scale "$KNATIVE_MAX_SCALE"
			toml_str gravitino_uri "$GRAVITINO_URI"
			toml_str lakehouse_warehouse "$LAKEHOUSE_WAREHOUSE"
		else
			toml_str service_slug "$SLUG"
			toml_str generation_profile "$GENERATION_PROFILE"
			toml_str db_name "$DB_NAME"
			toml_str project_slug "$PROJECT_SLUG"
			toml_str image_registry "$IMAGE_REGISTRY"
			toml_str github_org "$GITHUB_ORG"
			printf 'env_local = %s\n' "$ENV_LOCAL"
			printf 'env_dev = %s\n' "$ENV_DEV"
			printf 'env_staging = %s\n' "$ENV_STAGING"
			printf 'env_prod = %s\n' "$ENV_PROD"
			printf 'include_redis = %s\n' "$INCLUDE_REDIS"
			printf 'include_postgres = %s\n' "$INCLUDE_POSTGRES"
			printf 'include_s3 = %s\n' "$INCLUDE_S3"
			printf 'kafka_publish = %s\n' "$KAFKA_PUBLISH"
			printf 'kafka_source = %s\n' "$KAFKA_SOURCE"
			printf 'workload_deployment = %s\n' "$WORKLOAD_DEPLOYMENT"
			printf 'workload_strategy_type = "%s"\n' "$WORKLOAD_STRATEGY"
			printf 'workload_pdb_enabled = %s\n' "$PDB_ENABLED"
			printf 'enable_flagger = %s\n' "$ENABLE_FLAGGER"
			printf 'enable_image_updates = %s\n' "$IMAGE_UPDATES"
			printf 'enable_service_account = %s\n' "$ENABLE_SERVICE_ACCOUNT"
			printf 'service_account_cluster_wide = %s\n' "$SERVICE_ACCOUNT_CLUSTER_WIDE"
			toml_str service_account_api_group "$SERVICE_ACCOUNT_API_GROUP"
			toml_str service_account_resources "$SERVICE_ACCOUNT_RESOURCES"
			toml_str service_account_verbs "$SERVICE_ACCOUNT_VERBS"
			toml_str target_namespace_dev "$NS_DEV"
			if [[ "$ENV_STAGING" == "true" ]]; then
				toml_str target_namespace_staging "$NS_STAGING"
			fi
			if [[ "$ENV_PROD" == "true" ]]; then
				toml_str target_namespace_prod "$NS_PROD"
			fi
			toml_str pg_cluster "$PG_CLUSTER"
			toml_str pg_app_secret "$PG_APP_SECRET"
			toml_str pg_ca_secret "$PG_CA_SECRET"
			toml_str pg_pooler_host "$PG_POOLER_HOST"
			toml_str redis_url "$REDIS_URL"
			toml_str otel_endpoint "$OTEL_ENDPOINT"
			toml_str kafka_bootstrap_servers "${KAFKA_DEV:-kafka.kafka.svc.cluster.local:9092}"
			if [[ "$ENV_STAGING" == "true" ]]; then
				toml_str kafka_bootstrap_servers_staging "${KAFKA_STAGING:-kafka.staging.svc.cluster.local:9092}"
			fi
			if [[ "$ENV_PROD" == "true" ]]; then
				toml_str kafka_bootstrap_servers_prod "${KAFKA_PROD:-kafka.prod.svc.cluster.local:9092}"
			fi
			toml_str kafka_topic "$KAFKA_TOPIC"
			toml_str kafka_publish_topic "$KAFKA_PUBLISH_TOPIC"
			toml_str kafka_consumer_group "$KAFKA_CONSUMER_GROUP"
			toml_str kafka_source_topic "$KAFKA_SOURCE_TOPIC"
			toml_str replicas "$REPLICAS_OVERRIDE"
			printf 'pdb_enabled = %s\n' "$PDB_ENABLED"
			toml_str service_account "$SERVICE_ACCOUNT"
			toml_str canary_success_rate_threshold "$CANARY_SUCCESS_RATE_THRESHOLD"
			toml_str canary_latency_threshold_ms "$CANARY_LATENCY_THRESHOLD_MS"
		fi
	} > "$values_file"

	if [[ -e "$TARGET_DIR" && -n "$(ls -A "$TARGET_DIR" 2>/dev/null)" ]]; then
		if (( FORCE == 1 )); then
			warn "removing existing services/${SLUG} (--force)"
			rm -rf "$TARGET_DIR"
		else
			echo "Error: services/${SLUG} is not empty; pass --force only for a deliberate overwrite" >&2
			return 1
		fi
	fi
	mkdir -p "$TARGET_DIR"

	echo "== Generating services/${SLUG} (workload: $([[ "$WORKLOAD_DEPLOYMENT" == true ]] && echo Deployment || echo Knative)) =="
	if [[ -f "${TEMPLATE_REPO_URL}/${TEMPLATE_SUBFOLDER}/cargo-generate.toml" ]]; then
		( cd "$ROOT" && cargo generate --path "${TEMPLATE_REPO_URL}" "$TEMPLATE_SUBFOLDER" \
			--name "$SLUG" --init --values-file "$values_file" \
			--destination "services/$SLUG" ) || return 1
	elif [[ -f "${TEMPLATE_REPO_URL}/cargo-generate.toml" ]]; then
		( cd "$ROOT" && cargo generate --path "${TEMPLATE_REPO_URL}" \
			--name "$SLUG" --init --values-file "$values_file" \
			--destination "services/$SLUG" ) || return 1
	else
		( cd "$ROOT" && cargo generate --git "${TEMPLATE_REPO_URL}" "$TEMPLATE_SUBFOLDER" \
			--name "$SLUG" --init --values-file "$values_file" \
			"$REF_FLAG" "$TEMPLATE_REF" --destination "services/$SLUG" ) || return 1
	fi

	if [[ -d "${TARGET_DIR}/.git" ]]; then
		echo "Error: generated service contains a nested .git directory" >&2
		return 1
	fi

	write_service_values_snapshot "$TARGET_DIR" "$values_file" "$SLUG"

	python3 - "$ROOT/Cargo.toml" "services/$SLUG" <<'PYWORKSPACE'
import re
import sys

path, member = sys.argv[1], sys.argv[2]
text = open(path, encoding="utf-8").read()
if f'"{member}"' in text or f"'{member}'" in text:
    print(f"workspace member already present: {member}")
    sys.exit(0)
match = re.search(r"(?ms)^members\s*=\s*\[(.*?)\]", text)
if not match:
    raise SystemExit(f"Error: [workspace].members not found in {path}")
body = match.group(1).rstrip()
if body and not body.endswith(","):
    body += ","
body += f'\n  "{member}",\n'
open(path, "w", encoding="utf-8").write(
    text[: match.start(1)] + body + text[match.end(1):]
)
print(f"workspace member added: {member}")
PYWORKSPACE

	for env in dev staging prod; do
		overlay="${OVERLAYS}/${env}/kustomization.yaml"
		if [[ ! -f "$overlay" ]]; then
			continue
		fi
		line="  - ../../../services/${SLUG}/deploy/overlays/${env}"
		if grep -qF "services/${SLUG}/deploy/overlays/${env}" "$overlay"; then
			echo "$overlay: already registered"
			continue
		fi
		python3 - "$overlay" "$line" <<'PYOVERLAY'
import re
import sys

path, line = sys.argv[1], sys.argv[2]
text = open(path, encoding="utf-8").read()
match = re.search(r"(?m)^resources:\s*$", text)
if not match:
    raise SystemExit(f"Error: resources: not found in {path}")
text = text[: match.end()] + "\n" + line + text[match.end():]
open(path, "w", encoding="utf-8").write(text)
print(f"{path}: registered {line.strip()}")
PYOVERLAY
	done

	if [[ "$IMAGE_UPDATES" == true ]] && (( ${#ACTIVE_ENVS[@]} > 0 )); then
		for env in "${ACTIVE_ENVS[@]}"; do
			config="${ROOT}/deploy/flux/config/${env}/kustomization.yaml"
			[[ -f "$config" ]] || continue
			for file in flux-image-repository.yaml flux-image-policy.yaml; do
				path="../../../services/${SLUG}/deploy/flux/${file}"
				if grep -qF "$path" "$config"; then
					continue
				fi
				python3 - "$config" "  - ${path}" <<'PYFLUX'
import re
import sys

path, line = sys.argv[1], sys.argv[2]
text = open(path, encoding="utf-8").read()
match = re.search(r"(?m)^resources:\s*$", text)
if not match:
    raise SystemExit(f"Error: resources: not found in {path}")
text = text[: match.end()] + "\n" + line + text[match.end():]
open(path, "w", encoding="utf-8").write(text)
print(f"{path}: registered {line.strip()}")
PYFLUX
			done
		done
	fi

	if command -v cargo >/dev/null 2>&1; then
		if ! ( cd "$ROOT" && cargo metadata --no-deps --format-version 1 >/dev/null ); then
			echo "Error: cargo metadata failed after registration; inspect $ROOT/Cargo.toml and the new service manifest" >&2
			return 1
		fi
	fi

	rm -f "$values_file"
	trap - EXIT

	echo
	echo "✓ Service '${SLUG}' generated at services/${SLUG} (${TEMPLATE_SUBFOLDER})"
	echo "  Workload: $([[ "$WORKLOAD_DEPLOYMENT" == true ]] && echo Deployment || echo Knative)"
	echo "  Workspace member and enabled overlay registration updated."
	echo "  Generation inputs: services/${SLUG}/.cargo-generate/values.toml"
	echo "  Future service template updates: make template-update NAME=${SLUG}"
	echo
	echo "Next steps:"
	echo "  1. Review services/${SLUG}/README.md and services/${SLUG}/deploy."
	if [[ "$ENV_LOCAL" == "true" ]]; then
		local_build_target="dev-restart"
		echo "  2. Build the image with: make ${local_build_target} SERVICE=${SLUG}"
	else
		echo "  2. Build and push the image, then reconcile Flux."
	fi
	echo "  3. Commit the new service and reconcile Flux."
}

if (( DRY_RUN == 1 )); then
	echo "Dry run: no files were written and no generation was performed."
	exit 0
fi

generate_and_register
