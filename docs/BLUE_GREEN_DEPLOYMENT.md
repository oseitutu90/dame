# Blue-Green Deployment Strategy

**Application:** Dame (Ghanaian Checkers)  
**Platform:** Kubernetes with Istio Service Mesh  
**CI/CD:** Jenkins Pipeline  
**Last Updated:** February 2026

---

## Table of Contents

1. [Overview](#overview)
2. [Architecture](#architecture)
3. [Components](#components)
4. [Deployment Flow](#deployment-flow)
5. [Configuration Files](#configuration-files)
6. [Operations Guide](#operations-guide)
7. [Troubleshooting](#troubleshooting)

---

## Overview

### What is Blue-Green Deployment?

Blue-green deployment is a release strategy that maintains two identical production environments:

| Environment | Purpose |
|-------------|---------|
| **Blue** | Current production (receives live traffic) |
| **Green** | Staging for new release (receives no traffic until validated) |

### Benefits

- ✅ **Zero-downtime deployments** - Traffic switches instantly
- ✅ **Instant rollback** - Switch back to previous version immediately
- ✅ **Safe testing** - Validate green in production environment before switching
- ✅ **Reduced risk** - No mixed-version traffic during deployment

---

## Architecture

### High-Level Flow

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                              CI/CD Pipeline                                 │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│   Developer Push                                                            │
│        │                                                                    │
│        ▼                                                                    │
│   ┌──────────┐    ┌──────────┐    ┌──────────┐    ┌──────────┐             │
│   │  Build   │───▶│   Test   │───▶│  Push    │───▶│  Deploy  │             │
│   │  (Maven) │    │  (JUnit) │    │  (Jib)   │    │  (k8s)   │             │
│   └──────────┘    └──────────┘    └──────────┘    └──────────┘             │
│                                                        │                    │
│                                                        ▼                    │
│                                               ┌──────────────┐              │
│                                               │ Smoke Test   │              │
│                                               │ (curl /health)│             │
│                                               └───────┬──────┘              │
│                                                       │                     │
│                                                       ▼                     │
│                                               ┌──────────────┐              │
│                                               │Switch Traffic│              │
│                                               │(VirtualService)│            │
│                                               └──────────────┘              │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Kubernetes Architecture

```
                                    ┌─────────────────────────┐
                                    │      dame Service       │
                                    │  (main entry point)     │
                                    └───────────┬─────────────┘
                                                │
                                    ┌───────────▼─────────────┐
                                    │     VirtualService      │
                                    │   dame-vs (routing)     │
                                    └───────────┬─────────────┘
                                                │
                          ┌─────────────────────┴─────────────────────┐
                          │               DestinationRule             │
                          │            dame-dr (subsets)              │
                          └─────────────────────┬─────────────────────┘
                                                │
                    ┌───────────────────────────┴───────────────────────────┐
                    │                                                       │
          ┌─────────▼─────────┐                               ┌─────────────▼─────────┐
          │   subset: blue    │                               │    subset: green      │
          │   weight: 100%    │                               │    weight: 0%         │
          └─────────┬─────────┘                               └───────────┬───────────┘
                    │                                                     │
          ┌─────────▼─────────┐                               ┌───────────▼───────────┐
          │   dame-blue       │                               │    dame-green         │
          │   Deployment      │                               │    Deployment         │
          │   (1 replica)     │                               │    (1 replica)        │
          └───────────────────┘                               └───────────────────────┘
```

---

## Components

### Kubernetes Resources

| Resource | Name | Purpose |
|----------|------|---------|
| Deployment | `dame-blue` | Blue environment pods |
| Deployment | `dame-green` | Green environment pods |
| Service | `dame` | Main service (traffic entry) |
| Service | `dame-blue` | Direct access to blue pods |
| Service | `dame-green` | Direct access to green pods |
| VirtualService | `dame-vs` | Istio traffic routing |
| DestinationRule | `dame-dr` | Subset definitions |

### Labels

| Label | Blue Value | Green Value | Purpose |
|-------|------------|-------------|---------|
| `app.kubernetes.io/name` | `dame` | `dame` | App identification |
| `version` | `blue` | `green` | Subset routing |

---

## Deployment Flow

### Standard Deployment

```mermaid
sequenceDiagram
    participant Dev as Developer
    participant Git as GitHub
    participant Jen as Jenkins
    participant Reg as GHCR
    participant K8s as Kubernetes
    participant Ist as Istio

    Dev->>Git: git push
    Git->>Jen: Webhook trigger
    Jen->>Jen: Build & Test (Maven)
    Jen->>Reg: Push image (Jib)
    Jen->>K8s: kubectl set image dame-green
    K8s->>K8s: Rolling update green pods
    Jen->>K8s: kubectl wait --for=ready
    Jen->>K8s: curl /actuator/health
    Jen->>Ist: kubectl patch VirtualService
    Ist->>K8s: Route 100% to green
    Note over K8s: Traffic now on green
```

### Rollback

```mermaid
sequenceDiagram
    participant Ops as Operator
    participant Jen as Jenkins
    participant Ist as Istio
    participant K8s as Kubernetes

    Ops->>Jen: Trigger build (DEPLOY_COLOR=blue)
    Jen->>Ist: kubectl patch VirtualService
    Ist->>K8s: Route 100% to blue
    Note over K8s: Instant rollback complete
```

---

## Configuration Files

### 1. VirtualService (Traffic Routing)

**File:** `k8s/istio/virtual-service.yaml`

```yaml
apiVersion: networking.istio.io/v1beta1
kind: VirtualService
metadata:
  name: dame-vs
  namespace: dame
spec:
  hosts:
  - dame
  http:
  - route:
    - destination:
        host: dame
        subset: blue
      weight: 100          # Production traffic
    - destination:
        host: dame
        subset: green
      weight: 0            # No traffic until promoted
```

**Key Points:**

- `hosts: dame` - Routes traffic to the `dame` service
- `weight: 100/0` - All traffic to blue, none to green
- Jenkins patches this to switch traffic

---

### 2. DestinationRule (Subset Definitions)

**File:** `k8s/istio/destination-rule.yaml`

```yaml
apiVersion: networking.istio.io/v1beta1
kind: DestinationRule
metadata:
  name: dame-dr
  namespace: dame
spec:
  host: dame
  subsets:
  - name: blue
    labels:
      version: blue        # Matches dame-blue pods
  - name: green
    labels:
      version: green       # Matches dame-green pods
```

**Key Points:**

- Defines `blue` and `green` subsets
- Uses `version` label to identify pods
- Referenced by VirtualService for routing

---

### 3. Blue Deployment

**File:** `k8s/istio/deployment-blue.yaml`

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: dame-blue
  namespace: dame
  labels:
    app.kubernetes.io/name: dame
    version: blue
spec:
  replicas: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: dame
      version: blue
  template:
    metadata:
      labels:
        app.kubernetes.io/name: dame
        version: blue
    spec:
      containers:
      - name: dame
        image: ghcr.io/oseitutu90/dame:6a792392
        ports:
        - name: http
          containerPort: 8080
        env:
        - name: SPRING_PROFILES_ACTIVE
          value: "prod"
        - name: DB_HOST
          valueFrom:
            configMapKeyRef:
              name: dame-config
              key: DB_HOST
        - name: DB_NAME
          valueFrom:
            configMapKeyRef:
              name: dame-config
              key: DB_NAME
        - name: DB_USER
          valueFrom:
            configMapKeyRef:
              name: dame-config
              key: DB_USER
        - name: DB_PASSWORD
          valueFrom:
            secretKeyRef:
              name: dame-secrets
              key: DB_PASSWORD
        resources:
          requests:
            memory: "512Mi"
            cpu: "250m"
          limits:
            memory: "1Gi"
            cpu: "1000m"
        readinessProbe:
          httpGet:
            path: /actuator/health/readiness
            port: http
          initialDelaySeconds: 60
          periodSeconds: 10
        livenessProbe:
          httpGet:
            path: /actuator/health/liveness
            port: http
          initialDelaySeconds: 90
          periodSeconds: 30
      imagePullSecrets:
      - name: ghcr-secret
```

**Green Deployment:** Identical except:

- `name: dame-green`
- `version: green` labels

---

### 4. Preview Services

**File:** `k8s/istio/services-preview.yaml`

```yaml
# Direct access to blue pods (for smoke testing)
apiVersion: v1
kind: Service
metadata:
  name: dame-blue
  namespace: dame
spec:
  selector:
    app.kubernetes.io/name: dame
    version: blue
  ports:
  - port: 8080
    targetPort: 8080
    name: http
---
# Direct access to green pods (for smoke testing)
apiVersion: v1
kind: Service
metadata:
  name: dame-green
  namespace: dame
spec:
  selector:
    app.kubernetes.io/name: dame
    version: green
  ports:
  - port: 8080
    targetPort: 8080
    name: http
```

**Purpose:** Allows Jenkins to test specific deployment before switching traffic.

---

### 5. Jenkins RBAC

**File:** `k8s/istio/jenkins-rbac.yaml`

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: jenkins-deployer
rules:
- apiGroups: ["apps"]
  resources: ["deployments"]
  verbs: ["get", "list", "patch", "update", "watch"]
- apiGroups: ["networking.istio.io"]
  resources: ["virtualservices"]
  verbs: ["get", "list", "patch", "update"]
- apiGroups: [""]
  resources: ["pods"]
  verbs: ["create", "get", "list", "delete", "watch"]
- apiGroups: [""]
  resources: ["pods/exec"]
  verbs: ["create"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: jenkins-deployer-binding
subjects:
- kind: ServiceAccount
  name: default
  namespace: jenkins
roleRef:
  kind: ClusterRole
  name: jenkins-deployer
  apiGroup: rbac.authorization.k8s.io
```

**Permissions Granted:**

- Patch deployments (update images)
- Patch VirtualServices (switch traffic)
- Create/delete pods (smoke tests)

---

### 6. Jenkinsfile

**File:** `Jenkinsfile`

```groovy
pipeline {
  agent {
    kubernetes {
      yaml '''
        spec:
          containers:
          - name: maven
            image: maven:3.9.6-eclipse-temurin-21
            command: [sleep]
            args: [infinity]
          - name: kubectl
            image: alpine/k8s:1.28.4
            command: [cat]
            tty: true
        '''
    }
  }

  parameters {
    choice(name: 'DEPLOY_COLOR', choices: ['green', 'blue'], 
           description: 'Which color to deploy to')
    booleanParam(name: 'AUTO_SWITCH', defaultValue: true, 
                 description: 'Auto-switch traffic after deployment')
    booleanParam(name: 'SKIP_BUILD', defaultValue: false, 
                 description: 'Skip build, just deploy/switch')
  }

  stages {
    stage('Test')           { /* mvn -B test */ }
    stage('Build & Push')   { /* jib:build */ }
    stage('Deploy to Color') { 
      /* kubectl set image deployment/dame-${color} */ 
    }
    stage('Smoke Test')     { 
      /* kubectl wait && curl /actuator/health */ 
    }
    stage('Switch Traffic') { 
      /* kubectl patch virtualservice dame-vs */ 
    }
  }
}
```

**Parameters:**

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `DEPLOY_COLOR` | Choice | `green` | Target environment |
| `AUTO_SWITCH` | Boolean | `true` | Switch traffic after deploy |
| `SKIP_BUILD` | Boolean | `false` | Skip build, use existing image |

---

## Operations Guide

### Deploy New Version to Green

1. Navigate to Jenkins → `dame` job
2. Click **Build with Parameters**
3. Set:
   - `DEPLOY_COLOR`: **green**
   - `AUTO_SWITCH`: **checked**
   - `SKIP_BUILD`: **unchecked**
4. Click **Build**

### Rollback to Blue

1. Navigate to Jenkins → `dame` job
2. Click **Build with Parameters**
3. Set:
   - `DEPLOY_COLOR`: **blue**
   - `AUTO_SWITCH`: **checked**
   - `SKIP_BUILD`: **checked**
4. Click **Build**

### Manual Traffic Switch

```bash
# Switch all traffic to blue
kubectl patch virtualservice dame-vs -n dame --type=merge -p '{
  "spec": {"http": [{"route": [
    {"destination": {"host": "dame", "subset": "blue"}, "weight": 100},
    {"destination": {"host": "dame", "subset": "green"}, "weight": 0}
  ]}]}
}'

# Switch all traffic to green
kubectl patch virtualservice dame-vs -n dame --type=merge -p '{
  "spec": {"http": [{"route": [
    {"destination": {"host": "dame", "subset": "blue"}, "weight": 0},
    {"destination": {"host": "dame", "subset": "green"}, "weight": 100}
  ]}]}
}'
```

### Canary Testing (Gradual Rollout)

```bash
# 90% blue, 10% green
kubectl patch virtualservice dame-vs -n dame --type=merge -p '{
  "spec": {"http": [{"route": [
    {"destination": {"host": "dame", "subset": "blue"}, "weight": 90},
    {"destination": {"host": "dame", "subset": "green"}, "weight": 10}
  ]}]}
}'
```

### Check Current Traffic Distribution

```bash
kubectl get virtualservice dame-vs -n dame -o jsonpath='{.spec.http[0].route[*]}' | jq
```

### View Pod Status

```bash
kubectl get pods -n dame -L version
```

---

## Troubleshooting

### Issue: ImagePullBackOff

**Symptom:** Pods stuck in `ImagePullBackOff`

**Cause:** Image tag doesn't exist in GHCR

**Solution:**

```bash
# Check available tags
curl -s https://ghcr.io/v2/oseitutu90/dame/tags/list

# Update to valid tag
kubectl set image deployment/dame-blue dame=ghcr.io/oseitutu90/dame:<valid-tag> -n dame
```

### Issue: Smoke Test Timeout

**Symptom:** Jenkins fails at smoke test stage

**Cause:** Spring Boot takes ~60s to start

**Solution:** Pipeline includes retry logic:

- `kubectl wait --for=condition=ready` (180s timeout)
- Curl retry loop (3 attempts, 10s delay)

### Issue: Traffic Not Switching

**Symptom:** VirtualService patched but traffic still goes to old version

**Cause:** Pods may not have `version` label

**Solution:**

```bash
# Verify pod labels
kubectl get pods -n dame --show-labels | grep version

# Verify DestinationRule subsets match
kubectl get destinationrule dame-dr -n dame -o yaml
```

### Issue: Jenkins Permission Denied

**Symptom:** `Error from server (Forbidden)` in Jenkins

**Cause:** RBAC not applied

**Solution:**

```bash
kubectl apply -f k8s/istio/jenkins-rbac.yaml
```

---

## Related Documentation

- [CI/CD Pipeline Guide](./CI_CD_PIPELINE.md)
- [Architecture Guide](./ARCHITECTURE.md)
- [Istio VirtualService Reference](https://istio.io/latest/docs/reference/config/networking/virtual-service/)
- [Istio DestinationRule Reference](https://istio.io/latest/docs/reference/config/networking/destination-rule/)
