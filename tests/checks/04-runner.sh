#!/usr/bin/env bash
# Tests of tests/check.sh itself: a check file that cannot be parsed, or that
# ends the run on its own, must fail the run instead of passing silently. The
# runner is run on a throwaway directory of check files (CHECKS_DIR).

# runner_case NAME BODY EXPECTED: run the runner on a directory holding a check
# file with BODY and a healthy one; it must exit non-zero and print EXPECTED.
runner_case() {
  local dir out rc
  dir="$(mktemp -d)"
  printf '%s\n' "$2" > "$dir/10-broken.sh"
  printf '%s\n' ': # a healthy check file' > "$dir/20-fine.sh"
  out="$(CHECKS_DIR="$dir" bash tests/check.sh 2>&1)"
  rc=$?
  if [ "$rc" -eq 0 ]; then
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

# A healthy directory still passes.
runner_dir="$(mktemp -d)"
printf '%s\n' ': # a healthy check file' > "$runner_dir/10-fine.sh"
runner_rc=0
runner_out="$(CHECKS_DIR="$runner_dir" bash tests/check.sh 2>&1)" || runner_rc=$?
if [ "$runner_rc" -ne 0 ] || [ "$runner_out" != "check: all passed" ]; then
  problem tests/check.sh "a healthy check file must pass (got '$runner_out')"
fi
rm -rf "$runner_dir"
unset runner_dir runner_out runner_rc
