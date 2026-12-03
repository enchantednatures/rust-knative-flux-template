#!/usr/bin/env bash
#
# configure-knative-tracing.sh - point Knative's infrastructure tracing at the
# local Zipkin receiver exposed by the OTel collector.
#
# Knative Serving (activator, queue-proxy) and Knative Eventing (KafkaSource,
# PingSource adapters) read tracing configuration from a `config-tracing`
# ConfigMap in their own namespace. Without it they do not inject B3 headers,
# so the application trace is disconnected from the platform trace even though
# the app supports B3/W3C extraction.
#
# The script is idempotent and silently skips namespaces that are not installed
# (for example in Deployment mode, where Knative Serving is absent).

set -euo pipefail

COLLECTOR_ENDPOINT="${KNATIVE_TRACING_ENDPOINT:-http://otel-collector.observability.svc.cluster.local:9411/api/v2/spans}"

configured=0

for namespace in knative-serving knative-eventing; do
  if ! kubectl get namespace "$namespace" >/dev/null 2>&1; then
    continue
  fi

  kubectl apply -f - <<EOF
apiVersion: v1
kind: ConfigMap
metadata:
  name: config-tracing
  namespace: ${namespace}
data:
  backend: zipkin
  zipkin-endpoint: ${COLLECTOR_ENDPOINT}
  sample-rate: "1.0"
  debug: "false"
EOF

  configured=$((configured + 1))
done

if [ "$configured" -eq 0 ]; then
  echo "Knative Serving/Eventing not installed - skipping config-tracing"
else
  echo "Configured Knative tracing for ${configured} namespace(s) -> ${COLLECTOR_ENDPOINT}"
  echo "Note: existing Knative revisions may need a new revision (or a controller"
  echo "restart) before the queue-proxy picks up the updated tracing config."
fi
