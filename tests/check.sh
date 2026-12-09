#!/usr/bin/env bash
# Runs every check module in tests/checks/ and reports. No `set -e`: a failing
# check records a problem and the run goes on, so one run lists everything.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1

CHECK_LOG="$(mktemp)"
export CHECK_LOG

# A check file that calls `exit` would end the whole run, with its own status
# (0 passes the gate silently): CURRENT_MODULE names the file being loaded, so
# the exit trap can tell and fail the run.
CURRENT_MODULE=""
# shellcheck disable=SC2329 # invoked by the EXIT trap
finish() {
  local status=$?
  rm -f "$CHECK_LOG"
  if [[ -n "$CURRENT_MODULE" ]]; then
    echo "check: $CURRENT_MODULE: ended the run (exit $status)"
    exit 1
  fi
}
trap finish EXIT

# shellcheck source=tests/lib.sh
. tests/lib.sh

for module in "${CHECKS_DIR:-tests/checks}"/*.sh; do
  # A file that does not parse is a problem, not a silent skip.
  if ! syntax="$(bash -n "$module" 2>&1)"; then
    # bash -n prefixes its message with the path, which problem() prints already.
    problem "$module" "syntax error: ${syntax#"$module: "}"
    continue
  fi
  CURRENT_MODULE="$module"
  # shellcheck source=/dev/null
  . "$module"
  CURRENT_MODULE=""
done

count="$(wc -l < "$CHECK_LOG" | tr -d ' ')"
if [[ "$count" -eq 0 ]]; then
  echo "check: all passed"
  exit 0
fi
echo "check: $count problem(s) found"
exit 1
