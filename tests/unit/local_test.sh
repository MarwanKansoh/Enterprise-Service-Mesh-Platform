#!/usr/bin/env bash
. "$(dirname "$0")/helpers.sh"

# local_sh <subcommand>: sets $status and $out
local_sh() {
  status=0
  out=$("$REPO/scripts/local.sh" "$1" 2>&1) || status=$?
}

free_port() {
  while :; do
    port=$((20000 + RANDOM % 20000))
    nc -z 127.0.0.1 "$port" >/dev/null 2>&1 || break
  done
  echo "$port"
}

docker_down() {
  stub docker '[ "$1" != info ]'
  local_sh up
  [ "$status" -eq 1 ] || fail "status $status: $out"
  case $out in *"Docker is not running"*) ;; *) fail "output: $out" ;; esac
  [ ! -e "$TMP/kind.log" ] || fail "kind was called"
}

port_in_use() {
  port=$(free_port)
  nc -lk 127.0.0.1 "$port" >/dev/null 2>&1 &
  listener=$!
  trap 'kill $listener' EXIT
  . "$REPO/scripts/lib.sh"
  wait_for 10 "the listener" nc -z 127.0.0.1 "$port"
  export MESH_HTTP_PORT=$(free_port) MESH_HTTPS_PORT=$port
  local_sh up
  [ "$status" -eq 1 ] || fail "status $status: $out"
  case $out in *"$port"*) ;; *) fail "output: $out" ;; esac
  case $out in *MESH_HTTPS_PORT*) ;; *) fail "output: $out" ;; esac
  [ ! -e "$TMP/kind.log" ] || fail "kind was called"
}

down_only_named_cluster() {
  local_sh down
  [ "$status" -eq 0 ] || fail "status $status: $out"
  calls=$(grep '^delete' "$TMP/kind.log")
  [ "$calls" = "delete cluster --name mesh-local" ] || fail "calls: $calls"
}

bad_checksum() {
  # curl -o <file>: write a payload, and a checksum that does not match it
  stub curl 'while [ $# -gt 0 ]; do [ "$1" = -o ] && file=$2; shift; done
echo 0000000000000000000000000000000000000000000000000000000000000000 > "$file"'
  local_sh tools
  [ "$status" -eq 1 ] || fail "status $status: $out"
  case $out in *"Checksum mismatch"*) ;; *) fail "output: $out" ;; esac
  left=$(find "$REPO/.local" -type f)
  [ -z "$left" ] || fail "left behind: $left"
}

# An error that Bash 3.2 would turn into exit 0 because of the EXIT trap.
unbound_variable_fails() {
  sed '/^LOCAL_CLUSTER=/d' "$REPO/scripts/lib.sh" >"$TMP/lib.sh"
  cp "$TMP/lib.sh" "$REPO/scripts/lib.sh"
  local_sh down
  case $out in *"unbound variable"*) ;; *) fail "output: $out" ;; esac
  [ "$status" -ne 0 ] || fail "status 0: $out"
}

# istioctl ignores KUBECACHEDIR and caches under $HOME/.kube.
istioctl_keeps_out_of_home() {
  . "$REPO/scripts/lib.sh"
  mkdir -p "$LOCAL_DIR/bin" "$LOCAL_DIR/istio-$ISTIO_VERSION/bin"
  printf '#!/bin/sh\necho "kind v%s test"\n' "$KIND_VERSION" >"$LOCAL_DIR/bin/kind"
  printf '#!/bin/sh\necho "$HOME $*"\n' >"$LOCAL_DIR/istio-$ISTIO_VERSION/bin/istioctl"
  chmod +x "$LOCAL_DIR/bin/kind" "$LOCAL_DIR/istio-$ISTIO_VERSION/bin/istioctl"
  local_sh tools
  [ "$status" -eq 0 ] || fail "status $status: $out"
  got=$("$LOCAL_DIR/bin/istioctl" a "b c")
  [ "$got" = "$LOCAL_DIR/home a b c" ] || fail "local cluster: $got"
  # Another cluster's credential helper may need the real $HOME.
  got=$(MESH_KUBECONFIG=/some/file "$LOCAL_DIR/bin/istioctl")
  [ "$got" = "$HOME " ] || fail "other cluster: $got"
}

run_test docker_down
run_test port_in_use
run_test down_only_named_cluster
run_test bad_checksum
run_test unbound_variable_fails
run_test istioctl_keeps_out_of_home
exit $FAILED
