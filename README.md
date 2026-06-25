# Fraud Detection Inference — Azure AKS

Real-time ad fraud detection inference pipeline running on Azure Kubernetes Service (AKS) with GPU node pools, autoscaling, and a CPU fallback path.

## Architecture

```
Ad Bid Traffic (RTB)
        │
        ▼
  NGINX Ingress
        │
        ▼
  vLLM Inference Pod  ◄─── HPA / KEDA (scale on queue depth)
  (GPU node pool)              │
        │                      ▼
        │ GPU→CPU fallback  Azure Monitor (GPU%, p99 latency)
        ▼
  CPU Inference Pod
  (batch / overflow)
```

**SLA target**: p99 latency ≤ 100ms  
**Result**: ~15% reduction in fraudulent ad impressions  
**Cloud**: Azure AKS (`waresmedia-prod`)

## Stack

| Component | Technology |
|-----------|-----------|
| Inference server | [vLLM](https://github.com/vllm-project/vllm) |
| Orchestration | Azure AKS (Kubernetes 1.29) |
| GPU nodes | Standard_NC6s_v3 (NVIDIA V100), autoscale 1–4 |
| CPU fallback nodes | Standard_D4s_v3 |
| Autoscaling | HPA + KEDA (queue-depth trigger) |
| Observability | Azure Monitor + Prometheus |
| CI/CD | GitHub Actions → Azure Container Registry → AKS rolling deploy |

## Directory Structure

```
k8s/
  gpu-pool/
    deployment.yaml       # vLLM inference deployment on GPU nodes
    hpa.yaml              # Horizontal Pod Autoscaler
    service.yaml          # ClusterIP service
  cpu-pool/
    deployment.yaml       # CPU fallback deployment
  monitoring/
    azure-monitor-alert.json   # GPU utilisation + latency alert rules
scripts/
  scale-decision.sh       # GPU vs CPU routing logic (used by on-call runbook)
.github/
  workflows/
    deploy.yaml           # CI/CD pipeline
```

## Scaling Decision Logic

We scale GPU nodes (via HPA) when:
- Queue depth (pending inference requests) > 50
- GPU utilisation > 70% sustained for 2 min
- p99 latency trending above 80ms (20ms headroom before SLA breach)

We route to CPU inference when:
- GPU pool is at max replicas AND queue is still growing
- GPU node scale-up is in progress (cold start ~3 min for NC6s_v3)

```bash
./scripts/scale-decision.sh   # prints current routing recommendation
```

## Deployment

```bash
# Apply GPU pool manifests
kubectl apply -f k8s/gpu-pool/

# Apply CPU fallback
kubectl apply -f k8s/cpu-pool/

# Check HPA status
kubectl get hpa fraud-inference-hpa -n inference

# Watch pod scaling
kubectl get pods -n inference -w
```

## Alerting

Azure Monitor alert rules (see `k8s/monitoring/azure-monitor-alert.json`):
- **GPU utilisation > 70%** → page on-call, consider pre-scaling
- **p99 latency > 80ms** → auto-trigger HPA scale-up evaluation
- **Error rate > 1%** → page on-call immediately

## Cost Controls

- GPU nodes scale to zero overnight (no ad traffic 02:00–06:00 IST)
- CPU fallback handles any residual traffic at ~60% cost of GPU
- Node pool autoscaler min=1 (always 1 GPU node warm) to avoid cold-start SLA breach during morning ramp
