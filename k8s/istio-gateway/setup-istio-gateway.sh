#!/bin/bash
# Setup Istio Ingress Gateway for Dame
# Run this on the Ubuntu server (where kubectl has cluster access)

set -e

echo "=== Step 1: Install Istio Ingress Gateway via Helm ==="

# Add Istio Helm repo if not exists
helm repo add istio https://istio-release.storage.googleapis.com/charts 2>/dev/null || true
helm repo update

# Install Istio Ingress Gateway
helm upgrade --install istio-ingressgateway istio/gateway \
  --namespace istio-system \
  --set service.type=NodePort \
  --set service.ports[0].name=http2 \
  --set service.ports[0].port=80 \
  --set service.ports[0].targetPort=8080 \
  --set service.ports[0].nodePort=31080 \
  --set service.ports[1].name=https \
  --set service.ports[1].port=443 \
  --set service.ports[1].targetPort=8443 \
  --set service.ports[1].nodePort=31443 \
  --wait

echo "=== Step 2: Verify Istio Ingress Gateway is running ==="
kubectl get pods -n istio-system -l app=istio-ingressgateway
kubectl get svc -n istio-system istio-ingressgateway

echo "=== Step 3: Apply Dame Gateway and VirtualService ==="
kubectl apply -f gateway.yaml
kubectl apply -f virtualservice-gateway.yaml

echo "=== Step 4: Verify Gateway configuration ==="
kubectl get gateway -n dame
kubectl get vs -n dame

echo ""
echo "=== Done! ==="
echo "Istio Ingress Gateway is now available at:"
echo "  - NodePort: http://<NODE_IP>:31080"
echo ""
echo "Test with: curl -H 'Host: dame.local' http://<NODE_IP>:31080/actuator/health"
