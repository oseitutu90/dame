#!/bin/bash
# Halyard Setup Script for Dame Spinnaker Configuration
# Run this on the Ubuntu machine where Halyard is installed

set -e

echo "=== Step 1: Configure Docker Registry (GHCR) for Image Triggers ==="

# Enable Docker Registry provider
hal config provider docker-registry enable

# Create a file with your GHCR token (GitHub PAT with read:packages scope)
# Replace <YOUR_GITHUB_PAT> with your actual token
echo "<YOUR_GITHUB_PAT>" > ~/.ghcr-token
chmod 600 ~/.ghcr-token

# Add GHCR as a docker registry for triggers
hal config provider docker-registry account add ghcr-dame \
  --address ghcr.io \
  --username oseitutu90 \
  --password-file ~/.ghcr-token \
  --repositories oseitutu90/dame \
  --track-digests true

echo "=== Step 2: Configure Jenkins Integration ==="

# Enable Jenkins CI integration
hal config ci jenkins enable

# Add Jenkins master - you'll be prompted for the password
# Get the password from: kubectl get secret jenkins -n jenkins -o jsonpath='{.data.jenkins-admin-password}' | base64 -d
hal config ci jenkins master add jenkins-main \
  --address http://jenkins.jenkins.svc.cluster.local:8080 \
  --username admin \
  --password \
  --csrf true

echo "=== Step 3: Apply Changes ==="
hal deploy apply

echo "=== Done! ==="
echo "Spinnaker will restart with the new configuration."
echo "Wait for all pods to be Running: kubectl get pods -n spinnaker -w"
