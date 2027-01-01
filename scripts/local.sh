#!/usr/bin/env bash
# Manages the local kind cluster.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

MESH_HTTP_PORT=${MESH_HTTP_PORT:-8080}
MESH_HTTPS_PORT=${MESH_HTTPS_PORT:-8443}

# kind edits $KUBECONFIG, or ~/.kube/config without it.
export KUBECONFIG="$LOCAL_DIR/kubeconfig"
export PATH="$LOCAL_DIR/bin:$PATH"

# Every image the repo builds, one per line:
# <image> <build context> <namespace> <deployment that runs it>
IMAGES="
mesh-operator:dev services/mesh-operator mesh-system mesh-operator
"

STAGING=""
COMPLETED=""
# Bash 3.2 exits 0 on an unbound variable when an EXIT trap is set, so success
# is reported only if the script got to its end.
on_exit() {
  local status=$?
  [ -z "$STAGING" ] || rm -rf "$STAGING"
  if [ "$status" -eq 0 ] && [ -z "$COMPLETED" ]; then status=1; fi
  exit "$status"
}
trap on_exit EXIT

check_docker() {
  docker info >/dev/null 2>&1 || die "Docker is not running. Start Docker and try again."
}

# Asks Docker rather than kind, which may not be downloaded yet.
cluster_container_exists() {
  [ -n "$(docker ps -aq --filter "label=io.x-k8s.kind.cluster=$LOCAL_CLUSTER")" ]
}

check_port() {
  if nc -z 127.0.0.1 "$1" >/dev/null 2>&1; then
    die "Port $1 on 127.0.0.1 is already in use. Set $2 to a free port."
  fi
}

# An existing cluster holds the ports itself.
check_ports() {
  if cluster_container_exists; then return 0; fi
  check_port "$MESH_HTTP_PORT" MESH_HTTP_PORT
  check_port "$MESH_HTTPS_PORT" MESH_HTTPS_PORT
}

# download <url> <checksum-url> <file>; the checksum file starts with the hash.
download() {
  local url=$1 checksum_url=$2 file=$3 expected actual
  echo "Downloading $url"
  curl -fsSL --retry 3 -o "$file" "$url" || die "Download failed: $url"
  curl -fsSL --retry 3 -o "$file.checksum" "$checksum_url" || die "Download failed: $checksum_url"
  expected=$(awk '{print $1; exit}' "$file.checksum")
  actual=$(shasum -a 256 "$file" | awk '{print $1}')
  if [ "$expected" != "$actual" ]; then
    rm -f "$file" "$file.checksum"
    die "Checksum mismatch for $url"
  fi
}

new_staging_dir() {
  [ -z "$STAGING" ] || return 0
  mkdir -p "$LOCAL_DIR/tmp" "$LOCAL_DIR/bin"
  STAGING=$(mktemp -d "$LOCAL_DIR/tmp/download.XXXXXX")
}

cpu_arch() {
  case $(uname -m) in
    arm64 | aarch64) echo arm64 ;;
    x86_64) echo amd64 ;;
    *) die "Unsupported CPU: $(uname -m)" ;;
  esac
}

install_kind() {
  local kind=$LOCAL_DIR/bin/kind arch os asset url
  case $("$kind" version 2>/dev/null || true) in
    "kind v$KIND_VERSION "*) return 0 ;;
  esac
  arch=$(cpu_arch)
  os=$(uname -s | tr '[:upper:]' '[:lower:]')
  asset=kind-$os-$arch
  url=https://github.com/kubernetes-sigs/kind/releases/download/v$KIND_VERSION/$asset
  new_staging_dir
  download "$url" "$url.sha256sum" "$STAGING/$asset"
  chmod +x "$STAGING/$asset"
  mv "$STAGING/$asset" "$kind"
}

# Keeps the whole archive: later steps use its samples/addons.
install_istio() {
  local dir=$LOCAL_DIR/istio-$ISTIO_VERSION arch os asset url
  if [ ! -x "$dir/bin/istioctl" ]; then
    arch=$(cpu_arch)
    case $(uname -s) in
      Darwin) os=osx ;;
      Linux) os=linux ;;
      *) die "Unsupported system: $(uname -s)" ;;
    esac
    asset=istio-$ISTIO_VERSION-$os-$arch.tar.gz
    url=https://github.com/istio/istio/releases/download/$ISTIO_VERSION/$asset
    new_staging_dir
    download "$url" "$url.sha256" "$STAGING/$asset"
    tar -xzf "$STAGING/$asset" -C "$STAGING"
    rm -rf "$dir"
    mv "$STAGING/istio-$ISTIO_VERSION" "$dir"
  fi
  write_istioctl_wrapper
}

# istioctl caches under $HOME/.kube whatever KUBECACHEDIR says, so the local
# cluster gets a HOME inside .local/. With MESH_KUBECONFIG the real one stays,
# as that cluster's credential helper may need it.
write_istioctl_wrapper() {
  mkdir -p "$LOCAL_DIR/bin"
  # Moved into place: writing to an existing link would overwrite its target.
  cat >"$LOCAL_DIR/bin/istioctl.new" <<EOF
#!/bin/sh
local_dir=\$(cd "\$(dirname "\$0")/.." && pwd) || exit 1
[ -n "\${MESH_KUBECONFIG:-}" ] || HOME=\$local_dir/home
exec "\$local_dir/istio-$ISTIO_VERSION/bin/istioctl" "\$@"
EOF
  chmod +x "$LOCAL_DIR/bin/istioctl.new"
  mv -f "$LOCAL_DIR/bin/istioctl.new" "$LOCAL_DIR/bin/istioctl"
}

cmd_tools() {
  install_kind
  install_istio
}

node_ready() {
  kubectl wait --for=condition=Ready nodes --all --timeout=5s >/dev/null 2>&1
}

create_cluster() {
  local clusters config
  clusters=$(kind get clusters)
  if printf '%s\n' "$clusters" | grep -qx "$LOCAL_CLUSTER"; then
    # Restores .local/kubeconfig if it was removed.
    kind export kubeconfig --name "$LOCAL_CLUSTER" --kubeconfig "$LOCAL_DIR/kubeconfig"
  else
    config=$LOCAL_DIR/kind.yaml
    sed -e "s|__NODE_IMAGE__|$NODE_IMAGE|" \
      -e "s|__HTTP_PORT__|$MESH_HTTP_PORT|" \
      -e "s|__HTTPS_PORT__|$MESH_HTTPS_PORT|" \
      "$REPO_ROOT/infra/local/kind.yaml" >"$config"
    kind create cluster --name "$LOCAL_CLUSTER" --config "$config" --kubeconfig "$LOCAL_DIR/kubeconfig"
  fi
  use_local_cluster
  wait_for 120 "the node to be Ready" node_ready
}

cmd_cluster() {
  check_docker
  check_ports
  cmd_tools
  create_cluster
}

# Builds and loads one image. A deployment that runs it is restarted, because an
# unchanged tag would leave its pods on the old image.
load_image() {
  local image=$1 context=$2 namespace=$3 deployment=$4 found
  docker build --quiet --tag "$image" "$REPO_ROOT/$context" &&
    kind load docker-image "$image" --name "$LOCAL_CLUSTER" &&
    found=$(kubectl -n "$namespace" get deployment "$deployment" --ignore-not-found -o name) &&
    { [ -z "$found" ] || kubectl -n "$namespace" rollout restart "$found"; }
}

cmd_images() {
  local image context namespace deployment pid pids="" failed=""
  check_docker
  command -v kind >/dev/null 2>&1 || install_kind
  use_local_cluster
  while read -r image context namespace deployment; do
    [ -n "$image" ] || continue
    load_image "$image" "$context" "$namespace" "$deployment" </dev/null &
    pids="$pids $!"
  done <<<"$IMAGES"
  for pid in $pids; do
    wait "$pid" || failed=1
  done
  [ -z "$failed" ] || die "Not every image was built and loaded; see the errors above."
}

cmd_down() {
  check_docker
  command -v kind >/dev/null 2>&1 || install_kind
  kind delete cluster --name "$LOCAL_CLUSTER"
  rm -f "$LOCAL_DIR/kubeconfig"
}

case ${1:-} in
  up) cmd_cluster ;;
  down) cmd_down ;;
  tools) cmd_tools ;;
  cluster) cmd_cluster ;;
  images) cmd_images ;;
  *) die "Usage: local.sh <up|down|tools|cluster|images>" ;;
esac
COMPLETED=1
