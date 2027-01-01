#!/usr/bin/env bash
. "$(dirname "$0")/helpers.sh"

load_lib() {
  . "$REPO/scripts/lib.sh"
  touch "$REPO/.local/kubeconfig"
}

uses_local_kubeconfig_by_default() {
  load_lib
  export KUBECONFIG=/other
  use_cluster
  [ "$KUBECONFIG" = "$LOCAL_DIR/kubeconfig" ] || fail "KUBECONFIG=$KUBECONFIG"
  [ "$KUBECACHEDIR" = "$LOCAL_DIR/kube-cache" ] || fail "KUBECACHEDIR=$KUBECACHEDIR"
}

mesh_kubeconfig_overrides() {
  load_lib
  touch "$TMP/x"
  export MESH_KUBECONFIG="$TMP/x"
  use_cluster
  [ "$KUBECONFIG" = "$TMP/x" ] || fail "KUBECONFIG=$KUBECONFIG"
}

no_kubeconfig_dies() {
  load_lib
  rm "$REPO/.local/kubeconfig"
  status=0
  out=$( (use_cluster) 2>&1 ) || status=$?
  [ "$status" -eq 1 ] || fail "status $status"
  case $out in *"make local-up"*) ;; *) fail "output: $out" ;; esac
  case $out in *MESH_KUBECONFIG*) ;; *) fail "output: $out" ;; esac
}

local_ignores_override() {
  load_lib
  touch "$TMP/x"
  export MESH_KUBECONFIG="$TMP/x"
  use_local_cluster
  [ "$KUBECONFIG" = "$LOCAL_DIR/kubeconfig" ] || fail "KUBECONFIG=$KUBECONFIG"
  [ -z "${MESH_KUBECONFIG:-}" ] || fail "child scripts would still see the override"
}

local_rejects_other_context() {
  load_lib
  export STUB_CONTEXT=prod
  status=0
  (use_local_cluster) || status=$?
  [ "$status" -eq 1 ] || fail "status $status"
}

wait_for_times_out() {
  load_lib
  start=$SECONDS
  status=0
  wait_for 2 thing false || status=$?
  [ "$status" -eq 1 ] || fail "status $status"
  [ $((SECONDS - start)) -lt 6 ] || fail "took $((SECONDS - start))s"
}

run_test uses_local_kubeconfig_by_default
run_test mesh_kubeconfig_overrides
run_test no_kubeconfig_dies
run_test local_ignores_override
run_test local_rejects_other_context
run_test wait_for_times_out
exit $FAILED
