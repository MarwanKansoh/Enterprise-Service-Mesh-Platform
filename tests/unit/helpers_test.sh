#!/usr/bin/env bash
# Tests the harness itself.
. "$(dirname "$0")/helpers.sh"

# On Bash 3.2 this exits 0, so the exit status alone cannot be trusted.
unbound_variable_under_exit_trap() {
  trap 'true' EXIT
  echo "$never_set"
}

out=$(run_test unbound_variable_under_exit_trap; echo "FAILED=$FAILED")
case $out in
  "FAIL unbound_variable_under_exit_trap"*FAILED=1) echo "ok   run_test_reports_hidden_errors" ;;
  *)
    echo "FAIL run_test_reports_hidden_errors"
    echo "$out" | sed 's/^/  /'
    exit 1
    ;;
esac
