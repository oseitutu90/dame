# Spinnaker Setup Documentation for Dame

## Overview
This document covers the migration from ArgoCD to Spinnaker for blue-green deployments of the Dame application using Istio for traffic management.

## Architecture

```
┌──────────────┐    ┌──────────────┐    ┌──────────────┐
│   GitHub     │───▶│   Jenkins    │───▶│     GHCR     │
│  (main push) │    │  (CI: test,  │    │ (dame:sha)   │
└──────────────┘    │   build,push)│    └──────┬───────┘
                    └──────────────┘           │
                                               │ Docker Trigger
                                               ▼
                    ┌──────────────────────────────────────┐
                    │              SPINNAKER               │
                    │  ┌─────────┬──────────┬───────────┐  │
                    │  │ Patch   │   Wait   │  Switch   │  │
                    │  │ Image   │  Stage   │  Traffic  │  │
                    └──┴────┬────┴────┬─────┴─────┬─────┴──┘
                            │         │           │
                            ▼         ▼           ▼
                    ┌───────────────────────────────────┐
                    │           KUBERNETES              │
                    │  dame-blue │ dame-green │ Istio   │
                    └───────────────────────────────────┘
```

## Current Status

### ✅ Working
| Component | Status | Details |
|-----------|--------|---------|
| Spinnaker Core | Running | All pods healthy in `spinnaker` namespace |
| Docker Registry | Configured | `ghcr-dame` account polling GHCR |
| Kubernetes Account | Working | `dame-k8s` with access to dame namespace |
| Dame Application | Created | Visible in Spinnaker UI |
| Blue-Green Pipeline | Working | kubectl-based stages with Istio |
| Istio Gateway | Working | External traffic via istio-ingress |

## Pipeline Details

### Dame Blue-Green Deploy Pipeline

The pipeline uses Spinnaker's `runJob` stages to execute kubectl commands, which provides reliable deployment and traffic switching.

**Stages:**
1. **Patch Deployment Image** - Uses `kubectl set image` to update the target deployment
2. **Wait for Readiness** - 30s wait for rollout to complete
3. **Switch Traffic** - Uses `kubectl patch` to update Istio VirtualService weights

**Key Features:**
- Istio sidecar disabled for job pods (annotation: `sidecar.istio.io/inject: "false"`)
- Uses `jenkins-deployer` ServiceAccount with RBAC for deployments and virtualservices
- TTL for automatic job cleanup

### Trigger
- **Type**: Docker Registry
- **Account**: ghcr-dame
- **Repository**: oseitutu90/dame
- **Tag Pattern**: `^[0-9a-f]{7,12}$` (git short SHA)

### Parameters
| Parameter | Description | Default | Options |
|-----------|-------------|---------|---------|
| targetColor | Deployment color to update | green | blue, green |
| imageTag | Image tag to deploy | latest | - |

## Spinnaker Access

### URLs (via port-forward)
```bash
# From Mac via Tailscale
kubectl port-forward svc/spin-deck -n spinnaker 9000:9000 &
kubectl port-forward svc/spin-gate -n spinnaker 8084:8084 &
```

- **UI (Deck)**: http://localhost:9000
- **API (Gate)**: http://localhost:8084

## Manual Pipeline Execution

### Via API
```bash
curl -X POST "http://localhost:8084/pipelines/dame/Dame%20Blue-Green%20Deploy" \
  -H "Content-Type: application/json" \
  -d '{"parameters": {"targetColor": "green", "imageTag": "abc1234"}}'
```

### Check Pipeline Status
```bash
# Get execution ID from trigger response, then:
curl -s "http://localhost:8084/pipelines/{EXECUTION_ID}" | jq '{status, stages: [.stages[] | {name, status}]}'
```

## Verification Commands

### Check Current Deployments
```bash
kubectl get deploy -n dame -o jsonpath='{range .items[*]}{.metadata.name}: {.spec.template.spec.containers[0].image}{"\n"}{end}'
```

### Check Traffic Routing
```bash
kubectl get vs dame-vs -n dame -o jsonpath='{range .spec.http[0].route[*]}Subset: {.destination.subset}, Weight: {.weight}{"\n"}{end}'
```

### Test Health via Istio Gateway
```bash
ISTIO_PORT=$(kubectl get svc istio-ingress -n istio-system -o jsonpath='{.spec.ports[?(@.port==80)].nodePort}')
curl -H "Host: dame.local" http://localhost:$ISTIO_PORT/actuator/health
```

## Files

| File | Purpose |
|------|---------|
| `k8s/spinnaker/dame-pipeline.json` | Blue-green pipeline (runJob/kubectl) |
| `k8s/spinnaker/jenkins-deployer-rbac.yaml` | RBAC for kubectl jobs |
| `k8s/istio-gateway/gateway.yaml` | Istio Gateway for external traffic |
| `k8s/istio-gateway/virtualservice-gateway.yaml` | VirtualService with Gateway and mesh |

## Prerequisites

### 1. RBAC for Jenkins Deployer
```bash
kubectl apply -f k8s/spinnaker/jenkins-deployer-rbac.yaml
```

### 2. Istio Gateway Resources
```bash
kubectl apply -f k8s/istio-gateway/gateway.yaml
kubectl apply -f k8s/istio-gateway/virtualservice-gateway.yaml
```

### 3. Environment Variables
Ensure both dame-blue and dame-green deployments have the required environment variables:
- DB_HOST (from ConfigMap dame-config)
- DB_NAME (from ConfigMap dame-config)
- DB_USER (from ConfigMap dame-config)
- DB_PASSWORD (from Secret dame-secrets)
- SPRING_PROFILES_ACTIVE=prod

## Troubleshooting

### Pipeline Job Pods Failing
If job pods can't connect to Kubernetes API, ensure the Istio sidecar injection is disabled:
```yaml
spec:
  template:
    metadata:
      annotations:
        sidecar.istio.io/inject: "false"
```

### Check Spinnaker Logs
```bash
kubectl logs -f deploy/spin-clouddriver -n spinnaker | grep -i error
kubectl logs -f deploy/spin-orca -n spinnaker | grep -i error
```

### Verify Credentials
```bash
curl http://localhost:8084/credentials | jq '.[].name'
```

## Halyard Configuration

Halyard runs on the Ubuntu server at `192.168.1.18`.

### Docker Registry Setup
```bash
hal config provider docker-registry account add ghcr-dame \
  --address ghcr.io \
  --username oseitutu90 \
  --password-file ~/.ghcr-token \
  --repositories oseitutu90/dame \
  --track-digests
```

### Kubernetes Account Setup
```bash
hal config provider kubernetes account add dame-k8s \
  --context kubernetes-admin@kubernetes \
  --namespaces dame \
  --provider-version V2
```

### Apply Changes
```bash
sudo chown -R $USER:$USER ~/.kube
sudo -E hal deploy apply
```
