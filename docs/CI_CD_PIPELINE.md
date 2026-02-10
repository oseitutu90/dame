# Dame CI/CD Pipeline - Complete Guide

## Table of Contents

1. [Architecture Overview](#architecture-overview)
2. [Pipeline Flow](#pipeline-flow)
3. [Infrastructure Components](#infrastructure-components)
4. [Configuration Reference](#configuration-reference)
5. [Setting Up a New App for Blue-Green](#setting-up-a-new-app-for-blue-green)
6. [Best Practices](#best-practices)
7. [Automation Improvements](#automation-improvements)
8. [Troubleshooting](#troubleshooting)

---

## Architecture Overview

### High-Level Architecture

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                              DEVELOPER WORKFLOW                              │
└─────────────────────────────────────────────────────────────────────────────┘
                                      │
                                      │ git push
                                      ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                           CONTINUOUS INTEGRATION                             │
│  ┌──────────────┐    ┌──────────────┐    ┌──────────────┐                   │
│  │   GitHub     │───▶│   Jenkins    │───▶│    GHCR      │                   │
│  │  (Source)    │    │  (Build/Test)│    │   (Images)   │                   │
│  └──────────────┘    └──────────────┘    └──────────────┘                   │
└─────────────────────────────────────────────────────────────────────────────┘
                                      │
                                      │ Webhook Trigger (instant)
                                      ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                          CONTINUOUS DEPLOYMENT                               │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                         SPINNAKER PIPELINE                            │   │
│  │                                                                       │   │
│  │  ┌──────────┐   ┌──────────┐   ┌──────────┐   ┌──────────┐          │   │
│  │  │ Deploy   │──▶│  Smoke   │──▶│  Switch  │──▶│Guardrail │          │   │
│  │  │ Inactive │   │   Test   │   │  Traffic │   │ (2 min)  │          │   │
│  │  └──────────┘   └──────────┘   └──────────┘   └──────────┘          │   │
│  │        │                                            │                │   │
│  │        │              ┌──────────┐   ┌──────────┐   │                │   │
│  │        │              │  Health  │──▶│  Auto    │◄──┘                │   │
│  │        │              │  Check   │   │ Rollback │                    │   │
│  │        │              └──────────┘   └──────────┘                    │   │
│  │        │                    │              ▲                         │   │
│  │        │                    └──────────────┘ (on failure)            │   │
│  │        ▼                                                             │   │
│  │   Auto-detect active/inactive color                                  │   │
│  └──────────────────────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────────────────────┘
                                      │
                                      ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                              KUBERNETES                                      │
│  ┌──────────────────────────────────────────────────────────────────────┐   │
│  │                         ISTIO SERVICE MESH                            │   │
│  │                                                                       │   │
│  │    ┌─────────────┐              ┌─────────────┐                      │   │
│  │    │  dame-blue  │◄────────────▶│ dame-green  │                      │   │
│  │    │ (active)    │    Istio     │ (standby)   │                      │   │
│  │    └──────┬──────┘  VirtualSvc  └──────┬──────┘                      │   │
│  │           │                            │                              │   │
│  │           └──────────┬─────────────────┘                              │   │
│  │                      ▼                                                │   │
│  │              ┌──────────────┐                                         │   │
│  │              │ dame Service │                                         │   │
│  │              └──────┬───────┘                                         │   │
│  │                     ▼                                                 │   │
│  │            ┌────────────────┐                                         │   │
│  │            │ Istio Gateway  │◄──── External Traffic                   │   │
│  │            └────────────────┘                                         │   │
│  └──────────────────────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Blue-Green Deployment Strategy

```
BEFORE DEPLOYMENT:                    AFTER DEPLOYMENT:
┌─────────────────────┐               ┌─────────────────────┐
│     dame-blue       │               │     dame-blue       │
│   image: v1.0.0     │               │   image: v1.0.0     │
│   traffic: 100%     │──────────────▶│   traffic: 0%       │
└─────────────────────┘               └─────────────────────┘

┌─────────────────────┐               ┌─────────────────────┐
│    dame-green       │               │    dame-green       │
│   image: v1.0.0     │               │   image: v1.1.0     │
│   traffic: 0%       │──────────────▶│   traffic: 100%     │
└─────────────────────┘               └─────────────────────┘
         │                                     │
         │          Spinnaker Pipeline         │
         └─────────────────────────────────────┘
```

---

## Pipeline Flow

### Complete Flow: Code to Production

| Step | Component | Action | Duration |
|------|-----------|--------|----------|
| 1 | Developer | `git push origin main` | - |
| 2 | GitHub | Webhook triggers Jenkins | ~1s |
| 3 | Jenkins | Clone, test, build with Jib | ~3-5 min |
| 4 | GHCR | Image pushed `dame:<sha>` | ~30s |
| 5 | Jenkins | Trigger Spinnaker via webhook | ~1s |
| 6 | Spinnaker | Deploy to inactive color (auto-detect) | ~30s |
| 7 | Kubernetes | Rolling update, pods ready | ~60-90s |
| 8 | Spinnaker | Smoke test on new deployment | ~30s |
| 9 | Spinnaker | Switch 100% traffic to new version | ~5s |
| 10 | Spinnaker | Guardrail observation period | 2 min |
| 11 | Spinnaker | Health check validation | ~100s |
| 12 | Spinnaker | Auto-rollback if health check fails | (conditional) |

**Total time: ~5-7 minutes from push to production** (faster than polling)

### Detailed Stage Breakdown

#### Stage 1: CI - Jenkins Build

```groovy
// Jenkinsfile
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
                    volumeMounts:
                    - name: maven-cache
                      mountPath: /root/.m2
                  volumes:
                  - name: maven-cache
                    persistentVolumeClaim:
                      claimName: maven-repo-pvc
            '''
            defaultContainer 'maven'
        }
    }
    stages {
        stage('Test') {
            steps {
                sh 'mvn -B test'
            }
        }
        stage('Build & Push') {
            steps {
                withCredentials([usernamePassword(
                    credentialsId: 'ghcr-creds',
                    usernameVariable: 'REGISTRY_USER',
                    passwordVariable: 'REGISTRY_PASS'
                )]) {
                    sh '''
                        mvn -B -Pproduction \
                          com.google.cloud.tools:jib-maven-plugin:build \
                          -Djib.to.image=ghcr.io/oseitutu90/dame:${GIT_COMMIT:0:8} \
                          -Djib.to.auth.username=$REGISTRY_USER \
                          -Djib.to.auth.password=$REGISTRY_PASS
                    '''
                }
            }
        }
    }
}
```

#### Stage 2: CD - Spinnaker Pipeline

The pipeline executes three stages:

1. **Patch Deployment Image**: Updates the inactive color's deployment
2. **Wait for Readiness**: Allows Kubernetes rollout to complete
3. **Switch Traffic**: Updates Istio VirtualService weights

---

## Infrastructure Components

### Component Matrix

| Component | Namespace | Purpose | Access |
|-----------|-----------|---------|--------|
| Jenkins | `jenkins` | CI: Build, test, push | Tailscale: `ts-jenkins-*:8080` |
| Spinnaker Deck | `spinnaker` | CD UI | Tailscale: `100.92.54.118:9000` |
| Spinnaker Gate | `spinnaker` | CD API | Tailscale: `100.85.33.117:8084` |
| Dame Blue | `dame` | Production (color A) | Via Istio |
| Dame Green | `dame` | Production (color B) | Via Istio |
| Istio Gateway | `istio-system` | External ingress | NodePort 31315 |
| PostgreSQL | `dame` | Database | Internal only |

### Kubernetes Resources per App

```
namespace/
├── deployment-blue          # Blue version
├── deployment-green         # Green version
├── service                  # ClusterIP service
├── configmap                # App configuration
├── secret                   # Credentials
├── virtualservice           # Istio traffic routing
├── destinationrule          # Istio subset definitions
├── gateway                  # Istio external access
└── serviceaccount           # RBAC for Spinnaker jobs
```

---

## Configuration Reference

### 1. Kubernetes Deployments

**deployment-blue.yaml** / **deployment-green.yaml**:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: dame-blue  # or dame-green
  namespace: dame
  labels:
    app.kubernetes.io/name: dame
    version: blue  # or green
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
        image: ghcr.io/oseitutu90/dame:latest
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
        - name: DB_PASSWORD
          valueFrom:
            secretKeyRef:
              name: dame-secrets
              key: DB_PASSWORD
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
        resources:
          requests:
            memory: "512Mi"
            cpu: "250m"
          limits:
            memory: "1Gi"
            cpu: "1000m"
      imagePullSecrets:
      - name: ghcr-secret
```

### 2. Istio Configuration

**virtualservice.yaml**:

```yaml
apiVersion: networking.istio.io/v1beta1
kind: VirtualService
metadata:
  name: dame-vs
  namespace: dame
spec:
  hosts:
  - "dame.local"
  - "dame"
  gateways:
  - dame-gateway
  - mesh
  http:
  - route:
    - destination:
        host: dame
        subset: blue
      weight: 100
    - destination:
        host: dame
        subset: green
      weight: 0
```

**destinationrule.yaml**:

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
      version: blue
  - name: green
    labels:
      version: green
```

**gateway.yaml**:

```yaml
apiVersion: networking.istio.io/v1beta1
kind: Gateway
metadata:
  name: dame-gateway
  namespace: dame
spec:
  selector:
    istio: ingress
  servers:
  - port:
      number: 80
      name: http
      protocol: HTTP
    hosts:
    - "dame.local"
    - "*"
```

### 3. Spinnaker Pipeline

**dame-pipeline-refined.json** - Webhook-triggered pipeline with auto-detect, guardrails, and auto-rollback:

```json
{
  "name": "Dame Blue-Green Deploy",
  "application": "dame",
  "description": "Refined blue-green pipeline with auto-detect, guardrails, and auto-rollback",
  "triggers": [{
    "type": "webhook",
    "enabled": true,
    "source": "dame-deploy"
  }],
  "parameterConfig": [
    {"name": "imageDigest", "description": "Full image reference with SHA256 digest"},
    {"name": "imageTag", "description": "Image tag (git SHA)", "default": "latest"}
  ],
  "stages": [
    {
      "name": "Deploy to Inactive Color",
      "refId": "1",
      "type": "runJob",
      "comments": "Auto-detect inactive color, patch deployment, wait for rollout"
    },
    {
      "name": "Smoke Test",
      "refId": "2",
      "requisiteStageRefIds": ["1"],
      "type": "runJob",
      "comments": "Health check before traffic switch"
    },
    {
      "name": "Switch Traffic",
      "refId": "3",
      "requisiteStageRefIds": ["2"],
      "type": "runJob",
      "comments": "Switch 100% traffic to new deployment"
    },
    {
      "name": "Guardrail (2 min)",
      "refId": "4",
      "requisiteStageRefIds": ["3"],
      "type": "wait",
      "waitTime": 120,
      "comments": "Observation window"
    },
    {
      "name": "Health Check",
      "refId": "5",
      "requisiteStageRefIds": ["4"],
      "type": "runJob",
      "failPipeline": false,
      "continuePipeline": true,
      "comments": "Post-switch health validation (5 checks over 100s)"
    },
    {
      "name": "Auto-Rollback",
      "refId": "6",
      "requisiteStageRefIds": ["5"],
      "type": "runJob",
      "stageEnabled": {
        "expression": "${#stage('Health Check')['status'].toString() == 'TERMINAL'}"
      },
      "comments": "Rollback on health check failure"
    }
  ]
}
```

Key features of the refined pipeline:
- **Webhook trigger**: Instant trigger from Jenkins (no polling delay)
- **Auto-detect color**: Queries VirtualService to find inactive color
- **Smoke test**: Validates new deployment before traffic switch
- **Guardrail period**: 2-minute observation window after traffic switch
- **Health check**: 5 checks over 100 seconds with 80% pass threshold
- **Auto-rollback**: Automatically reverts traffic if health check fails

### 4. RBAC for Spinnaker Jobs

**jenkins-deployer-rbac.yaml**:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: jenkins-deployer
  namespace: dame
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: jenkins-deployer-role
  namespace: dame
rules:
- apiGroups: ["apps"]
  resources: ["deployments"]
  verbs: ["get", "list", "patch", "update", "watch"]
- apiGroups: ["networking.istio.io"]
  resources: ["virtualservices"]
  verbs: ["get", "list", "patch", "update"]
- apiGroups: [""]
  resources: ["pods"]
  verbs: ["get", "list", "watch"]
- apiGroups: [""]
  resources: ["pods/exec"]
  verbs: ["create"]  # Required for smoke tests via kubectl exec
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: jenkins-deployer-binding
  namespace: dame
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: jenkins-deployer-role
subjects:
- kind: ServiceAccount
  name: jenkins-deployer
  namespace: dame
```

---

## Setting Up a New App for Blue-Green

### Prerequisites Checklist

- [ ] Kubernetes cluster with Istio installed
- [ ] Spinnaker installed with Kubernetes provider
- [ ] Docker registry (GHCR, Docker Hub, etc.)
- [ ] Jenkins for CI (or alternative)
- [ ] Application with health endpoints

### Step-by-Step Setup

#### Step 1: Create Namespace and Base Resources

```bash
# Create namespace with Istio injection
kubectl create namespace myapp
kubectl label namespace myapp istio-injection=enabled

# Create secrets
kubectl create secret docker-registry ghcr-secret \
  -n myapp \
  --docker-server=ghcr.io \
  --docker-username=<user> \
  --docker-password=<token>

kubectl create secret generic myapp-secrets \
  -n myapp \
  --from-literal=DB_PASSWORD=<password>

# Create configmap
kubectl create configmap myapp-config \
  -n myapp \
  --from-literal=DB_HOST=postgres.myapp.svc \
  --from-literal=DB_NAME=myapp
```

#### Step 2: Create Blue and Green Deployments

**Important**: Labels must match the service selector. If using ArgoCD commonLabels, include them:

```yaml
# deployment-blue.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: myapp-blue
  namespace: myapp
  labels:
    app.kubernetes.io/name: myapp
    app.kubernetes.io/managed-by: argocd  # Match if service uses commonLabels
    app.kubernetes.io/part-of: myapp-app   # Match if service uses commonLabels
    version: blue
spec:
  replicas: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: myapp
      app.kubernetes.io/managed-by: argocd
      app.kubernetes.io/part-of: myapp-app
      version: blue
  template:
    metadata:
      labels:
        app.kubernetes.io/name: myapp
        app.kubernetes.io/managed-by: argocd
        app.kubernetes.io/part-of: myapp-app
        version: blue
    spec:
      containers:
      - name: myapp
        image: ghcr.io/<org>/myapp:latest
        ports:
        - containerPort: 8080
        env:
        - name: DB_HOST
          valueFrom:
            configMapKeyRef:
              name: myapp-config
              key: DB_HOST
        readinessProbe:
          httpGet:
            path: /health/ready
            port: 8080
          initialDelaySeconds: 30
      imagePullSecrets:
      - name: ghcr-secret
```

Create identical `deployment-green.yaml` with `blue` replaced by `green`.

#### Step 3: Create Service

```yaml
apiVersion: v1
kind: Service
metadata:
  name: myapp
  namespace: myapp
spec:
  selector:
    app.kubernetes.io/name: myapp
  ports:
  - port: 80
    targetPort: 8080
```

#### Step 4: Create Istio Resources

```yaml
# virtualservice.yaml
apiVersion: networking.istio.io/v1beta1
kind: VirtualService
metadata:
  name: myapp-vs
  namespace: myapp
spec:
  hosts:
  - "myapp.local"
  - "myapp"
  gateways:
  - myapp-gateway
  - mesh
  http:
  - route:
    - destination:
        host: myapp
        subset: blue
      weight: 100
    - destination:
        host: myapp
        subset: green
      weight: 0
---
# destinationrule.yaml
apiVersion: networking.istio.io/v1beta1
kind: DestinationRule
metadata:
  name: myapp-dr
  namespace: myapp
spec:
  host: myapp
  subsets:
  - name: blue
    labels:
      version: blue
  - name: green
    labels:
      version: green
---
# gateway.yaml
apiVersion: networking.istio.io/v1beta1
kind: Gateway
metadata:
  name: myapp-gateway
  namespace: myapp
spec:
  selector:
    istio: ingress
  servers:
  - port:
      number: 80
      name: http
      protocol: HTTP
    hosts:
    - "myapp.local"
```

#### Step 5: Create RBAC for Spinnaker

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: spinnaker-deployer
  namespace: myapp
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: spinnaker-deployer-role
  namespace: myapp
rules:
- apiGroups: ["apps"]
  resources: ["deployments"]
  verbs: ["get", "list", "patch", "update", "watch"]
- apiGroups: ["networking.istio.io"]
  resources: ["virtualservices"]
  verbs: ["get", "list", "patch", "update"]
- apiGroups: [""]
  resources: ["pods"]
  verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: spinnaker-deployer-binding
  namespace: myapp
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: spinnaker-deployer-role
subjects:
- kind: ServiceAccount
  name: spinnaker-deployer
  namespace: myapp
```

#### Step 6: Create Spinnaker Application

```bash
# Via API
curl -X POST http://<gate>:8084/applications \
  -H "Content-Type: application/json" \
  -d '{
    "name": "myapp",
    "email": "team@example.com",
    "cloudProviders": "kubernetes",
    "instancePort": 8080
  }'
```

#### Step 7: Create Spinnaker Pipeline

Create `myapp-pipeline.json`:

```json
{
  "name": "MyApp Blue-Green Deploy",
  "application": "myapp",
  "description": "Blue-green deployment with Istio traffic switching",
  "triggers": [{
    "type": "docker",
    "enabled": true,
    "account": "ghcr-myapp",
    "organization": "<org>",
    "registry": "ghcr.io",
    "repository": "<org>/myapp",
    "tag": "^[0-9a-f]{7,12}$"
  }],
  "parameterConfig": [
    {
      "name": "targetColor",
      "default": "green",
      "hasOptions": true,
      "options": [{"value": "green"}, {"value": "blue"}]
    },
    {
      "name": "imageTag",
      "default": "latest"
    }
  ],
  "stages": [
    {
      "name": "Patch Deployment Image",
      "type": "runJob",
      "refId": "1",
      "requisiteStageRefIds": [],
      "account": "myapp-k8s",
      "manifest": {
        "apiVersion": "batch/v1",
        "kind": "Job",
        "metadata": {
          "generateName": "patch-deploy-",
          "namespace": "myapp"
        },
        "spec": {
          "backoffLimit": 0,
          "ttlSecondsAfterFinished": 120,
          "template": {
            "metadata": {
              "annotations": {"sidecar.istio.io/inject": "false"}
            },
            "spec": {
              "restartPolicy": "Never",
              "serviceAccountName": "spinnaker-deployer",
              "containers": [{
                "name": "kubectl",
                "image": "bitnami/kubectl:latest",
                "command": ["/bin/sh", "-c"],
                "args": ["kubectl set image deployment/myapp-${TARGET_COLOR} myapp=ghcr.io/<org>/myapp:${IMAGE_TAG} -n myapp && kubectl rollout status deployment/myapp-${TARGET_COLOR} -n myapp --timeout=300s"],
                "env": [
                  {"name": "TARGET_COLOR", "value": "${ parameters.targetColor }"},
                  {"name": "IMAGE_TAG", "value": "${ parameters.imageTag }"}
                ]
              }]
            }
          }
        }
      }
    },
    {
      "name": "Wait for Readiness",
      "type": "wait",
      "refId": "2",
      "requisiteStageRefIds": ["1"],
      "waitTime": 30
    },
    {
      "name": "Switch Traffic",
      "type": "runJob",
      "refId": "3",
      "requisiteStageRefIds": ["2"],
      "account": "myapp-k8s",
      "manifest": {
        "apiVersion": "batch/v1",
        "kind": "Job",
        "metadata": {
          "generateName": "switch-traffic-",
          "namespace": "myapp"
        },
        "spec": {
          "backoffLimit": 0,
          "ttlSecondsAfterFinished": 60,
          "template": {
            "metadata": {
              "annotations": {"sidecar.istio.io/inject": "false"}
            },
            "spec": {
              "restartPolicy": "Never",
              "serviceAccountName": "spinnaker-deployer",
              "containers": [{
                "name": "kubectl",
                "image": "bitnami/kubectl:latest",
                "command": ["/bin/sh", "-c"],
                "args": ["ACTIVE=${TARGET_COLOR}; INACTIVE=$([ \"$ACTIVE\" = \"blue\" ] && echo \"green\" || echo \"blue\"); kubectl patch virtualservice myapp-vs -n myapp --type=merge -p '{\"spec\":{\"http\":[{\"route\":[{\"destination\":{\"host\":\"myapp\",\"subset\":\"'$ACTIVE'\"},\"weight\":100},{\"destination\":{\"host\":\"myapp\",\"subset\":\"'$INACTIVE'\"},\"weight\":0}]}]}}'"],
                "env": [
                  {"name": "TARGET_COLOR", "value": "${ parameters.targetColor }"}
                ]
              }]
            }
          }
        }
      }
    }
  ]
}
```

Save the pipeline:

```bash
curl -X POST http://<gate>:8084/pipelines \
  -H "Content-Type: application/json" \
  -d @myapp-pipeline.json
```

---

## Best Practices

### 1. Deployment Strategy

| Practice | Recommendation |
|----------|----------------|
| **Replica count** | Keep both colors at same replica count |
| **Resource limits** | Always set requests and limits |
| **Health probes** | Use both readiness and liveness probes |
| **Graceful shutdown** | Implement proper termination handling |
| **PodDisruptionBudget** | Set minAvailable for production |

### 2. Image Tagging

```bash
# DO: Use immutable tags
ghcr.io/org/app:a1b2c3d4  # Git SHA
ghcr.io/org/app:v1.2.3    # Semantic version

# DON'T: Use mutable tags
ghcr.io/org/app:latest    # Can change unexpectedly
ghcr.io/org/app:dev       # Ambiguous
```

### 3. Environment Configuration

```yaml
# DO: Use ConfigMaps and Secrets
env:
- name: DB_HOST
  valueFrom:
    configMapKeyRef:
      name: app-config
      key: DB_HOST

# DON'T: Hardcode values
env:
- name: DB_HOST
  value: "postgres.prod.internal"  # Hard to change
```

### 4. Istio Configuration

| Practice | Why |
|----------|-----|
| **Disable sidecar for jobs** | Jobs don't need mesh networking |
| **Use mesh gateway** | Enables service-to-service routing |
| **Keep inactive at 0% weight** | Clean traffic separation |
| **Use subsets, not services** | Single service endpoint, multiple versions |

### 5. Pipeline Safety

```json
// DO: Limit concurrent executions
"limitConcurrent": true,
"keepWaitingPipelines": false,

// DO: Use proper timeouts
"waitTime": 30,  // Wait stage
"--timeout=300s" // kubectl rollout
```

### 6. RBAC Principles

```yaml
# DO: Minimal permissions per namespace
rules:
- apiGroups: ["apps"]
  resources: ["deployments"]
  verbs: ["get", "patch"]  # Only what's needed

# DON'T: Cluster-wide permissions
rules:
- apiGroups: ["*"]
  resources: ["*"]
  verbs: ["*"]  # Too broad
```

---

## Automation Improvements

### 1. Auto-Detect Inactive Color

Add a pre-stage to automatically detect which color is inactive:

```json
{
  "name": "Detect Inactive Color",
  "type": "runJob",
  "refId": "0",
  "manifest": {
    "spec": {
      "template": {
        "spec": {
          "containers": [{
            "args": ["ACTIVE=$(kubectl get vs myapp-vs -n myapp -o jsonpath='{.spec.http[0].route[?(@.weight==100)].destination.subset}'); echo \"INACTIVE=$([ $ACTIVE = 'blue' ] && echo 'green' || echo 'blue')\" > /tmp/color"],
            "env": []
          }]
        }
      }
    }
  }
}
```

### 2. Smoke Test Stage

Add automated testing before traffic switch:

```json
{
  "name": "Smoke Test",
  "type": "runJob",
  "refId": "2.5",
  "requisiteStageRefIds": ["2"],
  "manifest": {
    "spec": {
      "template": {
        "spec": {
          "containers": [{
            "name": "curl",
            "image": "curlimages/curl:latest",
            "args": ["curl -sf http://myapp-${TARGET_COLOR}.myapp.svc:8080/actuator/health || exit 1"]
          }]
        }
      }
    }
  }
}
```

### 3. Automatic Rollback

Add a rollback pipeline or manual judgment:

```json
{
  "name": "Rollback on Failure",
  "type": "runJob",
  "refId": "4",
  "requisiteStageRefIds": ["3"],
  "stageEnabled": {
    "type": "expression",
    "expression": "#stage('Switch Traffic').status == 'FAILED_CONTINUE'"
  },
  "manifest": {
    "spec": {
      "template": {
        "spec": {
          "containers": [{
            "args": ["kubectl patch virtualservice myapp-vs -n myapp --type=merge -p '{\"spec\":{\"http\":[{\"route\":[{\"destination\":{\"host\":\"myapp\",\"subset\":\"'$INACTIVE'\"},\"weight\":100},{\"destination\":{\"host\":\"myapp\",\"subset\":\"'$ACTIVE'\"},\"weight\":0}]}]}}'"]
          }]
        }
      }
    }
  }
}
```

### 4. Slack/Email Notifications

```json
"notifications": [
  {
    "type": "slack",
    "address": "#deployments",
    "when": ["pipeline.starting", "pipeline.complete", "pipeline.failed"]
  }
]
```

### 5. Canary Deployment Extension

Modify traffic switch for gradual rollout:

```json
{
  "stages": [
    {"name": "10% Canary", "weight": {"active": 10, "inactive": 90}},
    {"name": "Wait 5min", "type": "wait", "waitTime": 300},
    {"name": "50% Canary", "weight": {"active": 50, "inactive": 50}},
    {"name": "Wait 5min", "type": "wait", "waitTime": 300},
    {"name": "100% Active", "weight": {"active": 100, "inactive": 0}}
  ]
}
```

### 6. GitOps Pipeline Definition

Store pipeline JSON in Git and sync automatically:

```bash
# k8s/spinnaker/sync-pipelines.sh
#!/bin/bash
for pipeline in k8s/spinnaker/*-pipeline.json; do
  app=$(jq -r '.application' "$pipeline")
  curl -X POST "http://gate:8084/pipelines" \
    -H "Content-Type: application/json" \
    -d @"$pipeline"
done
```

### 7. Terraform/Pulumi for Infrastructure

```hcl
# terraform/spinnaker.tf
resource "spinnaker_pipeline" "blue_green" {
  application = "myapp"
  name        = "Blue-Green Deploy"
  pipeline    = file("${path.module}/pipeline.json")
}
```

---

## Traffic Routing Architecture

### Current Setup

All traffic flows through Istio with Tailscale providing external access:

```
EXTERNAL TRAFFIC (via Tailscale)              INTERNAL TRAFFIC
────────────────────────────                  ────────────────
              │                                      │
              ▼                                      ▼
      ┌──────────────┐                      ┌──────────────┐
      │  Tailscale   │                      │  Istio Mesh  │
      │   Ingress    │                      │  (Sidecars)  │
      │100.107.64.29 │                      └──────┬───────┘
      └──────┬───────┘                             │
             │                                      │
             ▼                                      ▼
      ┌──────────────┐                      ┌──────────────┐
      │Istio Gateway │─────────────────────▶│VirtualService│
      │ dame-gateway │                      │   dame-vs    │
      └──────┬───────┘                      └──────┬───────┘
             │                                      │
             └──────────────────┬───────────────────┘
                                │
                    ┌───────────┴───────────┐
                    ▼                       ▼
             ┌──────────┐            ┌──────────┐
             │dame-blue │            │dame-green│
             │(100%)    │            │(0%)      │
             └──────────┘            └──────────┘
```

### Routing Behavior

| Traffic Type | Path | Blue-Green Behavior |
|--------------|------|---------------------|
| **External** (via Tailscale) | Istio Gateway → VirtualService | 100% to active color |
| **Internal** (service-to-service) | Istio Sidecar → VirtualService | 100% to active color |

### Access Methods

| Method | URL | Notes |
|--------|-----|-------|
| Tailscale direct | `http://100.107.64.29` | Requires `Host: dame.local` header |
| Tailscale hostname | `http://istio-system-istio-ingress` | Use with Host header |
| Local /etc/hosts | Add `100.107.64.29 dame.local` | Then access `http://dame.local` |

### Key Points

1. **Unified Routing**: Both external and internal traffic use the same VirtualService, ensuring consistent blue-green behavior.

2. **NGINX Removed**: The NGINX Ingress has been removed. All external access is now through the Istio Gateway via Tailscale.

3. **Host Header Required**: The Istio Gateway expects `Host: dame.local` to route correctly.

### Required Labels for Service Routing

Blue/green deployments must include these labels to be selected by the dame service:

```yaml
labels:
  app.kubernetes.io/name: dame
  app.kubernetes.io/managed-by: argocd
  app.kubernetes.io/part-of: dame-app
  version: blue  # or green
```

---

## Troubleshooting

### Common Issues

| Issue | Cause | Solution |
|-------|-------|----------|
| Pipeline job can't reach K8s API | Istio sidecar intercepting | Add `sidecar.istio.io/inject: "false"` |
| Image pull fails | Missing `ghcr-secret` | Create dockerconfigjson secret |
| Pods in CrashLoopBackOff | Missing env vars | Check ConfigMap/Secret references |
| Traffic not switching | VirtualService syntax | Verify JSON patch format |
| Rollout timeout | Slow health checks | Increase `initialDelaySeconds` |
| Smoke test exec fails | Missing RBAC | Add `pods/exec` permission to Role |
| Blue/green not in service endpoints | Label mismatch | Ensure pods have labels matching service selector |
| ArgoCD reverts changes | selfHeal enabled | Modify source files, not live cluster |
| Webhook trigger not firing | Gate URL wrong | Use internal URL: `spin-gate.spinnaker.svc:8084` |

### Debugging Commands

```bash
# Check current traffic weights
kubectl get vs dame-vs -n dame -o jsonpath='{range .spec.http[0].route[*]}Subset: {.destination.subset}, Weight: {.weight}{"\n"}{end}'

# Check deployment images
kubectl get deploy -n dame -o jsonpath='{range .items[*]}{.metadata.name}: {.spec.template.spec.containers[0].image}{"\n"}{end}'

# Check Spinnaker pipeline status
curl -s "http://gate:8084/applications/dame/pipelines?limit=5" | jq '.[] | {name, status, id}'

# Check pod health
kubectl get pods -n dame -l app.kubernetes.io/name=dame -o wide

# View Istio proxy logs
kubectl logs -n dame -l version=green -c istio-proxy --tail=50
```

---

## Quick Reference

### URLs

| Service | Tailscale URL |
|---------|---------------|
| Spinnaker UI | `http://100.92.54.118:9000` |
| Spinnaker API | `http://100.85.33.117:8084` |
| Jenkins | `http://ts-jenkins-*:8080` |
| Dame App (Istio) | `http://100.107.64.29` (Host: dame.local) |
| Istio Ingress | `istio-system-istio-ingress.tailnet` |

### Key Files

| File | Purpose |
|------|---------|
| `Jenkinsfile.spinnaker` | CI pipeline with Spinnaker webhook trigger |
| `k8s/istio/deployment-blue.yaml` | Blue deployment |
| `k8s/istio/deployment-green.yaml` | Green deployment |
| `k8s/istio/virtual-service.yaml` | Traffic routing |
| `k8s/istio/destination-rule.yaml` | Subset definitions |
| `k8s/istio/gateway.yaml` | Istio external access (via Tailscale) |
| `k8s/spinnaker/dame-pipeline-refined.json` | Refined Spinnaker pipeline |
| `k8s/spinnaker/jenkins-deployer-rbac.yaml` | Job permissions (incl. pods/exec) |

### Commands Cheat Sheet

```bash
# Trigger pipeline manually
curl -X POST "http://gate:8084/pipelines/dame/Dame%20Blue-Green%20Deploy" \
  -H "Content-Type: application/json" \
  -d '{"parameters": {"targetColor": "green", "imageTag": "abc1234"}}'

# Switch traffic manually
kubectl patch vs dame-vs -n dame --type=merge \
  -p '{"spec":{"http":[{"route":[{"destination":{"host":"dame","subset":"green"},"weight":100},{"destination":{"host":"dame","subset":"blue"},"weight":0}]}]}}'

# Rollback to previous color
kubectl patch vs dame-vs -n dame --type=merge \
  -p '{"spec":{"http":[{"route":[{"destination":{"host":"dame","subset":"blue"},"weight":100},{"destination":{"host":"dame","subset":"green"},"weight":0}]}]}}'
```
