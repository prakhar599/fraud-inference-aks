#!/usr/bin/env bash
# scale-decision.sh
# Prints current GPU vs CPU routing recommendation based on live cluster state.
# Used by on-call engineers and referenced in the runbook.

set -euo pipefail

NAMESPACE="inference"
GPU_DEPLOY="fraud-inference"
CPU_DEPLOY="fraud-inference-cpu"

echo "=== Fraud Inference Scaling Status ==="
echo ""

# Current HPA state
echo "[HPA]"
kubectl get hpa fraud-inference-hpa -n "$NAMESPACE" \
  --no-headers \
  -o custom-columns="CURRENT:.status.currentReplicas,DESIRED:.status.desiredReplicas,MAX:.spec.maxReplicas"

echo ""

# Pod status across both pools
echo "[Pods]"
kubectl get pods -n "$NAMESPACE" -l "app in (fraud-inference,fraud-inference-cpu)" \
  -o wide --no-headers | awk '{print $1, $3, $7}'

echo ""

# Quick latency check via Prometheus (if available)
PROM_HOST="${PROMETHEUS_HOST:-http://prometheus.monitoring.svc.cluster.local:9090}"
if curl -sf "$PROM_HOST/api/v1/query" \
  --data-urlencode 'query=histogram_quantile(0.99, rate(vllm_request_latency_seconds_bucket[2m])) * 1000' \
  -o /tmp/prom_result 2>/dev/null; then
  P99=$(jq -r '.data.result[0].value[1] // "N/A"' /tmp/prom_result)
  echo "[Latency] Current p99: ${P99}ms (SLA: 100ms)"
else
  echo "[Latency] Prometheus unreachable — check manually"
fi

echo ""
echo "[Recommendation]"
GPU_REPLICAS=$(kubectl get deploy "$GPU_DEPLOY" -n "$NAMESPACE" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
GPU_MAX=$(kubectl get hpa fraud-inference-hpa -n "$NAMESPACE" -o jsonpath='{.spec.maxReplicas}' 2>/dev/null || echo "4")

if [ "${GPU_REPLICAS}" -ge "${GPU_MAX}" ]; then
  echo "  GPU pool at max ($GPU_REPLICAS/$GPU_MAX). CPU fallback should be active."
  echo "  Action: monitor queue depth. If sustained, raise GPU pool max or pre-scale."
else
  echo "  GPU pool has headroom ($GPU_REPLICAS/$GPU_MAX). HPA handles scaling."
  echo "  Action: no manual intervention needed."
fi
