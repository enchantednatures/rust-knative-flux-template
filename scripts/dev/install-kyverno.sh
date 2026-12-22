#!/bin/bash
set -euo pipefail

# Local-dev only: installs Kyverno so the chart-rendered NamespacedValidatingPolicy
# guardrails (kyverno.scaling) are enforced on a Kind cluster. Requires
# cluster-admin on a throwaway local cluster. A real cluster is expected to
# already run Kyverno; skip this script there.
#
# The template's generated policies use `policies.kyverno.io/v1` by default,
# which needs Kyverno >= 1.17 (1.16 only has v1beta1). Override with:
#   KYVERNO_VERSION=1.16.1 make dev-kyverno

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

KYVERNO_VERSION="${KYVERNO_VERSION:-1.20.0}"
KYVERNO_NAMESPACE="${KYVERNO_NAMESPACE:-kyverno}"
INSTALL_URL="https://github.com/kyverno/kyverno/releases/download/v${KYVERNO_VERSION}/install.yaml"

echo "Installing Kyverno v${KYVERNO_VERSION} (local-dev only)..."
echo -e "${YELLOW}Note:${NC} this requires cluster-admin on a local/dev cluster."
echo ""

echo -e "${YELLOW}→${NC} Applying ${INSTALL_URL}..."
# Server-side apply: the client-side variant stores the whole manifest in the
# last-applied-configuration annotation, and Kyverno's CRDs exceed the 256 KiB
# annotation limit ("metadata.annotations: Too long"). Server-side apply does
# not write that annotation and is re-runnable.
kubectl apply --server-side --force-conflicts -f "$INSTALL_URL" || {
  echo -e "${RED}✗ Error: Failed to install Kyverno${NC}"
  exit 1
}

echo -e "${YELLOW}→${NC} Waiting for the NamespacedValidatingPolicy CRD..."
if ! kubectl wait --for=condition=Established \
  crd/namespacedvalidatingpolicies.policies.kyverno.io --timeout=2m; then
  echo -e "${RED}✗ Error: NamespacedValidatingPolicy CRD failed to become established${NC}"
  kubectl get crd/namespacedvalidatingpolicies.policies.kyverno.io -o yaml || true
  exit 1
fi

echo -e "${YELLOW}→${NC} Waiting for the Kyverno controllers..."
for deployment in kyverno-admission-controller kyverno-background-controller kyverno-reports-controller; do
  if ! kubectl wait --for=condition=Available \
    "deployment/${deployment}" -n "$KYVERNO_NAMESPACE" --timeout=5m; then
    echo -e "${RED}✗ Error: ${deployment} failed to become available${NC}"
    kubectl get pods -n "$KYVERNO_NAMESPACE" || true
    exit 1
  fi
done

# The admission webhook must have endpoints before a policy with
# failurePolicy: Fail can admit workloads.
echo -e "${YELLOW}→${NC} Waiting for the Kyverno admission webhook endpoints..."
if ! kubectl rollout status deployment/kyverno-admission-controller \
  -n "$KYVERNO_NAMESPACE" --timeout=5m; then
  echo -e "${RED}✗ Error: Kyverno admission controller did not roll out${NC}"
  exit 1
fi

echo ""
echo -e "${GREEN}✓ Kyverno v${KYVERNO_VERSION} installed successfully${NC}"
echo ""
KYVERNO_TARGET_NAMESPACE="$(kubectl config view --minify -o jsonpath='{..namespace}' 2>/dev/null || true)"
KYVERNO_TARGET_NAMESPACE="${KYVERNO_TARGET_NAMESPACE:-default}"
echo "Next: deploy the app (make dev-restart) and inspect the policies with"
echo "  kubectl get namespacedvalidatingpolicies -n ${KYVERNO_TARGET_NAMESPACE}"
