#!/bin/bash
set -euo pipefail

ISTIO_VERSION="1.20.0"
CLUSTER_NAME=${1:-"mesh-cluster"}
ENVIRONMENT=${2:-"prod"}

echo "Installing Istio ${ISTIO_VERSION} on cluster ${CLUSTER_NAME}"

# Download and install istioctl
curl -L https://istio.io/downloadIstio | ISTIO_VERSION=${ISTIO_VERSION} sh -
export PATH="$PWD/istio-${ISTIO_VERSION}/bin:$PATH"

# Create istio-system namespace
kubectl create namespace istio-system --dry-run=client -o yaml | kubectl apply -f -

# Label namespace for injection
kubectl label namespace istio-system istio-injection=enabled --overwrite

# Install Istio with custom configuration
istioctl install --set values.pilot.env.EXTERNAL_ISTIOD=false \
  --set values.global.meshID=mesh1 \
  --set values.global.multiCluster.clusterName=${CLUSTER_NAME} \
  --set values.global.network=network1 \
  --filename values-${ENVIRONMENT}.yaml \
  --verify

# Install Istio addons
kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.20/samples/addons/prometheus.yaml
kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.20/samples/addons/grafana.yaml
kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.20/samples/addons/jaeger.yaml
kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.20/samples/addons/kiali.yaml

# Wait for deployments
kubectl wait --for=condition=available --timeout=600s deployment/istiod -n istio-system
kubectl wait --for=condition=available --timeout=600s deployment/istio-ingressgateway -n istio-system
kubectl wait --for=condition=available --timeout=600s deployment/istio-egressgateway -n istio-system

# Enable automatic mTLS
kubectl apply -f - <<EOF
apiVersion: security.istio.io/v1beta1
kind: PeerAuthentication
metadata:
  name: default
  namespace: istio-system
spec:
  mtls:
    mode: STRICT
EOF

echo "Istio installation completed successfully"
echo "Verifying installation..."
istioctl verify-install