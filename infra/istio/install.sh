#!/usr/bin/env bash
# Installs Istio on the selected cluster.
# Usage: install.sh [cluster-name] [prod|local]
set -euo pipefail
. "$(dirname "$0")/../../scripts/lib.sh"

CLUSTER_NAME=${1:-mesh-cluster}
ENVIRONMENT=${2:-prod}
case $ENVIRONMENT in
  prod | local) ;;
  *) die "Unknown environment '$ENVIRONMENT': use prod or local" ;;
esac
PROFILES=$REPO_ROOT/infra/istio

use_cluster
found=$(istioctl version --remote=false --short) ||
  die "istioctl not found. Run 'make local-tools'."
[ "$found" = "client version: $ISTIO_VERSION" ] ||
  die "Need istioctl $ISTIO_VERSION, found '$found'. Run 'make local-tools'."

echo "Installing Istio $ISTIO_VERSION ($ENVIRONMENT) for $CLUSTER_NAME"

# istio-system must not get sidecars of its own.
kubectl get namespace istio-system >/dev/null 2>&1 || kubectl create namespace istio-system
kubectl label namespace istio-system istio-injection-

istioctl install -y \
  -f "$PROFILES/values-common.yaml" \
  -f "$PROFILES/values-$ENVIRONMENT.yaml" \
  --set "values.global.multiCluster.clusterName=$CLUSTER_NAME"

available() {
  kubectl -n istio-system wait --for=condition=Available "deployment/$1" --timeout=5s >/dev/null 2>&1
}
deployments="istiod istio-ingressgateway"
[ "$ENVIRONMENT" = local ] || deployments="$deployments istio-egressgateway"
for deployment in $deployments; do
  wait_for 300 "$deployment to be Available" available "$deployment"
done

echo "Istio $ISTIO_VERSION is installed"
