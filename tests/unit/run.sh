#!/usr/bin/env bash
# Runs every *_test.sh in parallel; fails if any of them fails.
cd "$(dirname "$0")" || exit 1
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

pids=""
for t in *_test.sh; do
  bash "$t" > "$out/$t" 2>&1 &
  pids="$pids $!:$t"
done

status=0
for entry in $pids; do
  t=${entry#*:}
  wait "${entry%%:*}" || status=1
  echo "== $t"
  cat "$out/$t"
done
exit $status
