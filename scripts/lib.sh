# Pinned versions, cluster selection and shared helpers. Source this file;
# loading it changes nothing.

KIND_VERSION=0.33.0
ISTIO_VERSION=1.32.2
NODE_IMAGE=kindest/node:v1.36.4@sha256:099e049362a1526b2db71494e1947aae99bd16290d7c895f2b7ea312e3cbfaed
LOCAL_CLUSTER=mesh-local
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
LOCAL_DIR=$REPO_ROOT/.local

die() {
  echo "$*" >&2
  exit 1
}

# Aim kubectl and friends at .local/kubeconfig, or at MESH_KUBECONFIG if set.
# The current context and ~/.kube/config are never used.
use_cluster() {
  local kubeconfig context
  kubeconfig=${MESH_KUBECONFIG:-$LOCAL_DIR/kubeconfig}
  [ -f "$kubeconfig" ] ||
    die "No kubeconfig at $kubeconfig. Run 'make local-up', or set MESH_KUBECONFIG to a kubeconfig file."
  export KUBECONFIG="$kubeconfig"
  # Keeps kubectl out of ~/.kube.
  export KUBECACHEDIR="$LOCAL_DIR/kube-cache"
  export PATH="$LOCAL_DIR/bin:$PATH"
  context=$(kubectl config current-context) || die "No current context in $kubeconfig"
  echo "Cluster: $context" >&2
}

# As use_cluster, but only ever the local kind cluster.
use_local_cluster() {
  # Unset, so that scripts started from here ignore it too.
  unset MESH_KUBECONFIG
  use_cluster
  [ "$(kubectl config current-context)" = "kind-$LOCAL_CLUSTER" ] ||
    die "$KUBECONFIG does not point at kind-$LOCAL_CLUSTER"
}

# wait_for <seconds> <description> <command...>
wait_for() {
  local limit=$1 description=$2 deadline
  shift 2
  deadline=$((SECONDS + limit))
  until "$@"; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "Timed out after ${limit}s waiting for $description" >&2
      return 1
    fi
    sleep 2
  done
}
