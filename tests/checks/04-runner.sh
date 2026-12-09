#!/usr/bin/env bash
# Tests of tests/check.sh itself: a check file that cannot be parsed, or that
# ends the run on its own, must fail the run instead of passing silently. The
# runner is run on a throwaway directory of check files (CHECKS_DIR).

# Recursion guard: if tests/check.sh ever ignored CHECKS_DIR, the nested run
# would source this file again, without end. The nested runs set the marker.
if [[ -n "${RUNNER_TEST_NESTED:-}" ]]; then
  problem tests/check.sh "the runner ignored CHECKS_DIR and loaded tests/checks/04-runner.sh again"
  return 0
fi

# runner_case NAME BODY EXPECTED: run the runner on a directory holding a check
# file with BODY and a healthy one; it must exit non-zero and print EXPECTED.
runner_case() {
  local dir out rc
  dir="$(mktemp -d)"
  printf '%s\n' "$2" > "$dir/10-broken.sh"
  printf '%s\n' ': # a healthy check file' > "$dir/20-fine.sh"
  out="$(RUNNER_TEST_NESTED=1 CHECKS_DIR="$dir" bash tests/check.sh 2>&1)"
  rc=$?
  if [[ "$rc" -eq 0 ]]; then
    problem tests/check.sh "$1: the run must fail (got exit 0: $out)"
  fi
  case "$out" in
    *"$3"*) ;;
    *) problem tests/check.sh "$1: the run must print '$3' (got '$out')" ;;
  esac
  rm -rf "$dir"
}

runner_case "syntax error" 'if true; then echo unterminated' '10-broken.sh: syntax error'
runner_case "exit 0 at load" 'exit 0' '10-broken.sh: ended the run'
runner_case "exit 1 at load" 'exit 1' '10-broken.sh: ended the run'

# The path appears once in the syntax-error message.
runner_dir="$(mktemp -d)"
printf '%s\n' 'if true; then echo unterminated' > "$runner_dir/10-broken.sh"
runner_out="$(RUNNER_TEST_NESTED=1 CHECKS_DIR="$runner_dir" bash tests/check.sh 2>&1)"
case "${runner_out//"$runner_dir/10-broken.sh"/@}" in
  *@*@*) problem tests/check.sh "the syntax-error message must print the file path once (got '$runner_out')" ;;
esac
rm -rf "$runner_dir"

# Decision: a healthy check file may end with a failing command (`false`): the
# run must still pass, only `exit` and a parse error fail it.
runner_dir="$(mktemp -d)"
printf '%s\n' 'false' > "$runner_dir/10-ends-false.sh"
runner_rc=0
runner_out="$(RUNNER_TEST_NESTED=1 CHECKS_DIR="$runner_dir" bash tests/check.sh 2>&1)" || runner_rc=$?
if [[ "$runner_rc" -ne 0 ]] || [[ "$runner_out" != "check: all passed" ]]; then
  problem tests/check.sh "a check file ending with a failing command must still pass (got '$runner_out')"
fi
rm -rf "$runner_dir"

# A healthy directory still passes.
runner_dir="$(mktemp -d)"
printf '%s\n' ': # a healthy check file' > "$runner_dir/10-fine.sh"
runner_rc=0
runner_out="$(RUNNER_TEST_NESTED=1 CHECKS_DIR="$runner_dir" bash tests/check.sh 2>&1)" || runner_rc=$?
if [[ "$runner_rc" -ne 0 ]] || [[ "$runner_out" != "check: all passed" ]]; then
  problem tests/check.sh "a healthy check file must pass (got '$runner_out')"
fi
rm -rf "$runner_dir"
unset runner_dir runner_out runner_rc
