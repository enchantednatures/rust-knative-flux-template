#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"

# Colors
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# Use existing KUBECONFIG if set, otherwise use local dev config
if [[ -z "${KUBECONFIG:-}" ]]; then
  KUBECONFIG_PATH="${PROJECT_ROOT}/.kubeconfig-dev"
  if [[ ! -f "$KUBECONFIG_PATH" ]]; then
    echo -e "${RED}✗ Error: Kubeconfig not found at ${KUBECONFIG_PATH}${NC}"
    echo "Run 'make dev-cluster' first"
    exit 1
  fi
  export KUBECONFIG="$KUBECONFIG_PATH"
fi

# kubectl wait errors immediately ("no matching resources found") when a label
# selector matches zero pods, but a freshly applied Deployment may need a
# moment to create its first pod. Wait for a matching pod to exist before
# waiting on its Ready condition.
wait_for_pods() {
  local namespace="$1" selector="$2" timeout="${3:-300}"
  local waited=0
  until [ -n "$(kubectl get pod -l "$selector" -n "$namespace" --no-headers 2>/dev/null)" ]; do
    if [ "$waited" -ge 120 ]; then
      echo "✗ timed out waiting for a pod matching '${selector}' in ${namespace}" >&2
      return 1
    fi
    sleep 2
    waited=$((waited + 2))
  done
  kubectl wait --for=condition=Ready pod -l "$selector" -n "$namespace" --timeout="${timeout}s"
}

echo "Deploying observability stack (required)..."
echo ""

# Create observability namespace
echo -e "${YELLOW}→${NC} Creating observability namespace..."
kubectl create namespace observability 2>/dev/null || true

# Deploy observability components
echo -e "${YELLOW}→${NC} Deploying Jaeger, Prometheus, OTel Collector, and (when enabled) Grafana..."
kubectl apply -k deploy/dev/observability || {
  echo -e "${RED}✗ Error: Failed to deploy observability stack${NC}"
  exit 1
}

# Validate Jaeger
echo -e "${YELLOW}→${NC} Waiting for Jaeger to be ready..."
if ! wait_for_pods observability app=jaeger 300; then
  echo -e "${RED}✗ Error: Jaeger failed to become ready${NC}"
  echo ""
  echo "=== Pod Status ==="
  kubectl get pods -n observability -l app=jaeger
  echo ""
  echo "=== Pod Logs ==="
  kubectl logs -l app=jaeger -n observability --tail=100 --all-containers=true 2>&1 || true
  echo ""
  echo "=== Pod Descriptions ==="
  kubectl describe pods -l app=jaeger -n observability | head -100
  echo ""
  echo "=== Events ==="
  kubectl get events -n observability --sort-by='.lastTimestamp' | tail -20
  exit 1
fi

# Validate OTel Collector - more lenient timeout
echo -e "${YELLOW}→${NC} Waiting for OpenTelemetry Collector to be ready..."
if ! wait_for_pods observability app=otel-collector 600; then
  echo -e "${RED}⚠ Warning: OTel Collector did not reach Ready state, but checking if it's running...${NC}"
  
  # Check if pod is actually running despite not being "Ready"
  OTEL_STATUS=$(kubectl get pods -n observability -l app=otel-collector -o jsonpath='{.items[0].status.phase}')
  if [[ "$OTEL_STATUS" == "Running" ]]; then
    echo -e "${YELLOW}⚠ OTel Collector is Running (no health checks configured)${NC}"
  else
    echo ""
    echo "=== Pod Status ==="
    kubectl get pods -n observability -l app=otel-collector
    echo ""
    echo "=== Pod Logs ==="
    kubectl logs -l app=otel-collector -n observability --tail=100 --all-containers=true 2>&1 || true
    echo ""
    echo "=== Pod Descriptions ==="
    kubectl describe pods -l app=otel-collector -n observability | head -100
    echo ""
    echo "=== Events ==="
    kubectl get events -n observability --sort-by='.lastTimestamp' | tail -20
    exit 1
  fi
fi

# Validate Prometheus
echo -e "${YELLOW}→${NC} Waiting for Prometheus to be ready..."
if ! wait_for_pods observability app=prometheus 300; then
  echo -e "${RED}✗ Error: Prometheus failed to become ready${NC}"
  echo ""
  echo "=== Pod Status ==="
  kubectl get pods -n observability -l app=prometheus
  echo ""
  echo "=== Pod Logs ==="
  kubectl logs -l app=prometheus -n observability --tail=100 --all-containers=true 2>&1 || true
  echo ""
  echo "=== Pod Descriptions ==="
  kubectl describe pods -l app=prometheus -n observability | head -100
  echo ""
  echo "=== Events ==="
  kubectl get events -n observability --sort-by='.lastTimestamp' | tail -20
  exit 1
fi

# Connect Knative's own traces (activator/queue-proxy/eventing adapters) to the
# collector's Zipkin receiver. Skipped when Knative is not installed.
echo -e "${YELLOW}→${NC} Configuring Knative infrastructure tracing..."
bash "${SCRIPT_DIR}/configure-knative-tracing.sh"

# Grafana is generated only when feature_grafana_dashboards is enabled. The
# deployment check keeps this script valid for projects without the feature.
if kubectl get deployment grafana -n observability >/dev/null 2>&1; then
  echo -e "${YELLOW}→${NC} Waiting for Grafana to be ready..."
  if ! wait_for_pods observability app=grafana 300; then
    echo -e "${RED}✗ Error: Grafana failed to become ready${NC}"
    echo ""
    echo "=== Pod Status ==="
    kubectl get pods -n observability -l app=grafana
    echo ""
    echo "=== Pod Logs ==="
    kubectl logs -l app=grafana -n observability --tail=100 --all-containers=true 2>&1 || true
    echo ""
    echo "=== Pod Descriptions ==="
    kubectl describe pods -l app=grafana -n observability | head -100
    echo ""
    echo "=== Events ==="
    kubectl get events -n observability --sort-by='.lastTimestamp' | tail -20
    exit 1
  fi
  echo -e "${GREEN}✓ Grafana dashboard provisioning is ready${NC}"
fi

echo ""
echo -e "${GREEN}✓ Observability stack deployed successfully${NC}"
kubectl get pods -n observability
echo ""
