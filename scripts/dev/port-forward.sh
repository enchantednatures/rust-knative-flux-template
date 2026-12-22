#!/bin/bash
#
# Port-forward the local development dependencies. When --service <slug> (or
# SERVICE=<slug>) is supplied, also forward that workload's Kubernetes Service
# to localhost:8080. Without a service the historic behaviour is unchanged:
# only the configured local dependencies (and observability) are forwarded.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
KUBECONFIG_PATH="${PROJECT_ROOT}/.kubeconfig-dev"

# Colors
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

SERVICE="${SERVICE:-}"
while [[ $# -gt 0 ]]; do
	case "$1" in
		--service)
			SERVICE="${2:-}"
			shift 2
			;;
		--service=*)
			SERVICE="${1#*=}"
			shift
			;;
		--help|-h)
			sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
			exit 0
			;;
		*)
			echo -e "${RED}✗ Unknown option: $1${NC}" >&2
			echo "Usage: $0 [--service <slug>]" >&2
			exit 2
			;;
	esac
done
SERVICE="${SERVICE//_/-}"

if [[ ! -f "$KUBECONFIG_PATH" ]]; then
  echo -e "${RED}✗ Error: Kubeconfig not found at ${KUBECONFIG_PATH}${NC}"
  echo "Run 'make dev-cluster' first"
  exit 1
fi

export KUBECONFIG="$KUBECONFIG_PATH"

SERVICE_NAME="{{ project_name | replace: "_", "-" }}"

echo "Setting up port forwarding to local services..."
echo ""

# Kill existing port-forwards
pkill -f "kubectl.*port-forward" 2>/dev/null || true
sleep 1

# Start port-forwards in background
{% if feature_redis %}
echo -e "${YELLOW}→${NC} Redis (6379)"
kubectl port-forward -n redis svc/redis 6379:6379 >/dev/null 2>&1 &
REDIS_PID=$!
{% endif %}

{% if workload_type == "Deployment" %}
echo -e "${YELLOW}→${NC} Application (8080)"
kubectl port-forward -n default svc/"${SERVICE_NAME}" 8080:{{ workload_service_port }} >/dev/null 2>&1 &
APP_PID=$!
{% endif %}

# RustFS if it exists
RUSTFS_PID=""
if kubectl get service rustfs -n rustfs 2>/dev/null >/dev/null; then
  echo -e "${YELLOW}→${NC} RustFS API (9000)"
  kubectl port-forward -n rustfs svc/rustfs 9000:9000 >/dev/null 2>&1 &
  RUSTFS_API_PID=$!
  
  echo -e "${YELLOW}→${NC} RustFS Console (9001)"
  kubectl port-forward -n rustfs svc/rustfs 9001:9001 >/dev/null 2>&1 &
  RUSTFS_CONSOLE_PID=$!
fi

# Observability
echo -e "${YELLOW}→${NC} Jaeger UI (16686)"
kubectl port-forward -n observability svc/jaeger 16686:16686 >/dev/null 2>&1 &
JAEGER_PID=$!

echo -e "${YELLOW}→${NC} Prometheus (9090)"
kubectl port-forward -n observability svc/prometheus 9090:9090 >/dev/null 2>&1 &
PROMETHEUS_PID=$!

{% if feature_grafana_dashboards %}
echo -e "${YELLOW}→${NC} Grafana (3000)"
kubectl port-forward -n observability svc/grafana 3000:3000 >/dev/null 2>&1 &
GRAFANA_PID=$!
{% endif %}

APP_FORWARDED=false
if [[ -n "$SERVICE" ]]; then
  if kubectl get service "$SERVICE" -n default 2>/dev/null >/dev/null; then
    APP_PORT=$(kubectl get service "$SERVICE" -n default -o jsonpath='{.spec.ports[0].port}' 2>/dev/null || echo 80)
    echo -e "${YELLOW}→${NC} Application: ${SERVICE} (8080 -> ${APP_PORT:-80})"
    kubectl port-forward -n default "svc/${SERVICE}" "8080:${APP_PORT:-80}" >/dev/null 2>&1 &
    APP_PID=$!
    APP_FORWARDED=true
  else
    echo -e "${RED}✗ Service/${SERVICE} not found; skipping application forward${NC}"
  fi
fi

echo ""
echo -e "${GREEN}✓ Port forwarding active${NC}"
echo ""
echo "Access your services:"
if [[ "$APP_FORWARDED" == "true" ]]; then
  echo "  • Application (${SERVICE}): http://localhost:8080"
else
  echo "  • Application:   http://localhost:8080"
fi
echo "  • Jaeger UI:     http://localhost:16686"
echo "  • Prometheus:    http://localhost:9090"
{% if feature_grafana_dashboards %}
echo "  • Grafana:       http://localhost:3000 (admin/admin)"
{% endif %}
{% if feature_redis %}
echo "  • Redis:         localhost:6379"
{% endif %}
if kubectl get service rustfs -n rustfs 2>/dev/null >/dev/null; then
  echo "  • RustFS API:     http://localhost:9000"
  echo "  • RustFS Console: http://localhost:9001 (rustfsadmin/rustfsadmin)"
fi
echo ""
echo "Press Ctrl+C to stop port forwarding..."
echo ""

# Keep script running
wait
