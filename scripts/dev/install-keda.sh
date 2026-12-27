#!/bin/bash
set -euo pipefail

# Local-dev only: installs KEDA and enables Knative Eventing's first-class
# Kafka consumer autoscaler (controller-autoscaler-keda). Requires
# cluster-admin on a throwaway local cluster. The Knative Eventing Kafka
# controller must already be installed (scripts/dev/install-knative-kafka.sh).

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
elif [[ ! -f "${KUBECONFIG}" ]]; then
  echo -e "${RED}✗ Error: Kubeconfig not found at ${KUBECONFIG}${NC}"
  echo "Check your KUBECONFIG environment variable"
  exit 1
fi

KEDA_VERSION="${KEDA_VERSION:-2.21.2}"
INSTALL_URL="https://github.com/kedacore/keda/releases/download/v${KEDA_VERSION}/keda-${KEDA_VERSION}.yaml"

echo "Installing KEDA v${KEDA_VERSION} (local-dev only)..."
echo -e "${YELLOW}Note:${NC} this requires cluster-admin on a local/dev cluster."
echo ""

echo -e "${YELLOW}→${NC} Applying ${INSTALL_URL}..."
# Server-side apply: KEDA's CRDs are large and client-side apply stores the
# whole manifest in metadata.annotations.last-applied-configuration, which
# can exceed the annotation limit. Server-side apply is also re-runnable.
kubectl apply --server-side --force-conflicts -f "$INSTALL_URL" || {
  echo -e "${RED}✗ Error: Failed to install KEDA${NC}"
  exit 1
}

echo -e "${YELLOW}→${NC} Waiting for the KEDA CRDs..."
for crd in scaledobjects.keda.sh scaledjobs.keda.sh triggerauthentications.keda.sh; do
  if ! kubectl wait --for=condition=Established "crd/${crd}" --timeout=2m; then
    echo -e "${RED}✗ Error: KEDA CRD ${crd} failed to become established${NC}"
    kubectl get "crd/${crd}" -o yaml || true
    exit 1
  fi
done

echo -e "${YELLOW}→${NC} Waiting for the KEDA deployments..."
for deployment in keda-operator keda-operator-metrics-apiserver keda-admission-webhooks; do
  if ! kubectl wait --for=condition=Available \
    "deployment/${deployment}" -n keda --timeout=5m; then
    echo -e "${RED}✗ Error: ${deployment} failed to become available${NC}"
    kubectl get pods -n keda || true
    exit 1
  fi
done

echo -e "${YELLOW}→${NC} Enabling Knative Kafka KEDA autoscaling..."
if ! kubectl get configmap config-kafka-features -n knative-eventing >/dev/null 2>&1; then
  echo -e "${RED}✗ Error: config-kafka-features not found in knative-eventing${NC}"
  echo "Install the Knative Eventing Kafka controller first (install-knative-kafka.sh)."
  exit 1
fi
kubectl -n knative-eventing patch configmap config-kafka-features \
  --type merge \
  -p '{"data":{"controller-autoscaler-keda":"enabled"}}' || {
  echo -e "${RED}✗ Error: Failed to enable controller-autoscaler-keda${NC}"
  exit 1
}

echo ""
echo -e "${GREEN}✓ KEDA v${KEDA_VERSION} installed and controller-autoscaler-keda enabled${NC}"
echo ""
