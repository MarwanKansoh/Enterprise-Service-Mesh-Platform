# Shared by the *_test.sh files. Each test runs in its own subshell against a
# throwaway copy of the repo, with stub docker, kind and kubectl on PATH.

SOURCE_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
FAILED=0

fail() { echo "  $*"; exit 1; }

# stub <name> <script body>
stub() {
  printf '#!/bin/sh\n%s\n' "$2" > "$TMP/stubs/$1"
  chmod +x "$TMP/stubs/$1"
}

setup() {
  mkdir -p "$TMP/repo/infra" "$TMP/repo/.local" "$TMP/stubs"
  cp -R "$SOURCE_ROOT/scripts" "$TMP/repo/"
  cp -R "$SOURCE_ROOT/infra/local" "$TMP/repo/infra/"
  stub docker 'exit 0'
  stub kind "echo \"\$*\" >> '$TMP/kind.log'"
  stub kubectl 'echo "${STUB_CONTEXT:-kind-mesh-local}"'
  PATH="$TMP/stubs:$PATH"
  REPO="$TMP/repo"
  unset MESH_KUBECONFIG KUBECONFIG MESH_HTTP_PORT MESH_HTTPS_PORT
}

run_test() {
  TMP=$(mktemp -d)
  TMP=$(cd "$TMP" && pwd -P)
  # Bash 3.2 exits 0 on an unbound variable when an EXIT trap is set, so a
  # test passes only if it also got to the end.
  ( set -eu; setup; "$1"; : > "$TMP/completed" ) > "$TMP/output" 2>&1
  if [ $? -eq 0 ] && [ -e "$TMP/completed" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1"
    sed 's/^/  /' "$TMP/output"
    FAILED=1
  fi
  rm -rf "$TMP"
}
