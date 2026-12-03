#!/usr/bin/env bash
# shellcheck disable=SC2329
# tests/test_pre_boot.sh
#
# TDD tests for scripts/pre-boot.sh (docs/PLAN.md task A2).
#
# These tests are written BEFORE the implementation exists, so they are
# expected to FAIL when first run. scripts/pre-boot.sh does not exist yet.
#
# Design decision (documented): we test sourcing (test_module_sources_cleanly),
# which means pre-boot.sh must NOT execute its root gate / main logic when
# sourced. The implementation must guard main execution behind
#   [[ "${BASH_SOURCE[0]}" == "${0}" ]]
# so sourcing is safe (option (a) in docs/PLAN.md). The root gate is then
# verified by executing pre-boot.sh directly as non-root
# (test_require_root_gate), expecting rc == 1 and "must run as root".
#
# pre-boot.sh is NOT executed fully in these tests (it installs packages /
# enables services — dangerous without root). Only: file exists, sources
# cleanly, bash -n, shellcheck, root gate, and that it calls require_root.
#
# Plain bash only — no bats/shunit2. Run from the repo root:
#     bash tests/test_pre_boot.sh
#
# Prints PASS/SKIP/FAIL per test and a summary; exits non-zero if any test
# fails.

# Deliberately no `set -e`: a failing assertion must not abort the runner.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PRE_BOOT_SH="$REPO_ROOT/scripts/pre-boot.sh"

PASS=0
FAIL=0
SKIP=0
TESTS=0

# --- assertion helpers -------------------------------------------------------

assert_eq() {
  # assert_eq ACTUAL EXPECTED "msg"
  local actual="$1" expected="$2" msg="${3:-}"
  if [[ "$actual" == "$expected" ]]; then
    return 0
  fi
  printf '  expected [%s] got [%s]%s\n' "$expected" "$actual" "${msg:+ — $msg}" >&2
  return 1
}

assert_contains() {
  # assert_contains HAYSTACK NEEDLE "msg"
  local haystack="$1" needle="$2" msg="${3:-}"
  if [[ "$haystack" == *"$needle"* ]]; then
    return 0
  fi
  printf '  expected to contain [%s]%s\n%s\n' "$needle" "${msg:+ — $msg}" "$haystack" >&2
  return 1
}

assert_matches() {
  # assert_matches ACTUAL REGEX "msg"
  local actual="$1" regex="$2" msg="${3:-}"
  if [[ "$actual" =~ $regex ]]; then
    return 0
  fi
  printf '  expected to match [%s]%s\n%s\n' "$regex" "${msg:+ — $msg}" "$actual" >&2
  return 1
}

assert_exit_code() {
  # assert_exit_code ACTUAL EXPECTED "msg"
  local actual="$1" expected="$2" msg="${3:-exit code}"
  assert_eq "$actual" "$expected" "$msg"
}

assert_succeeds() {
  # assert_succeeds CMD...  (passes if command exits 0)
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  [[ $rc -eq 0 ]]
}

assert_fails() {
  # assert_fails CMD...  (passes if command exits non-zero)
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  [[ $rc -ne 0 ]]
}

skip_if_missing() {
  # Return 0 (skip) when the given command is not installed, 1 otherwise.
  command -v "$1" >/dev/null 2>&1 || return 0
  return 1
}

# --- test runner -------------------------------------------------------------

run_test() {
  local name="$1"; shift
  TESTS=$((TESTS + 1))
  local out rc=0
  # Each test runs in a subshell so a `die`/exit inside the module cannot
  # kill the runner. stdout and stderr are both captured for diagnostics.
  out=$("$@" 2>&1) || rc=$?
  if [[ $rc -eq 2 ]]; then
    SKIP=$((SKIP + 1))
    printf 'SKIP: %s\n  %s\n' "$name" "$out"
  elif [[ $rc -eq 0 ]]; then
    PASS=$((PASS + 1))
    printf 'PASS: %s\n' "$name"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n  %s\n' "$name" "$out"
  fi
}

# --- tests -------------------------------------------------------------------

test_module_exists() {
  [[ -f "$PRE_BOOT_SH" ]]
}

test_module_sources_cleanly() {
  local rc=0
  # Sourcing pre-boot.sh must not execute the root gate (require_root) or any
  # package installs. pre-boot.sh guards its main logic behind
  # `[[ "${BASH_SOURCE[0]}" == "${0}" ]]`, so it is safe to import here.
  # shellcheck disable=SC1090,SC1091
  source "$PRE_BOOT_SH" 2>/tmp/opencode/test_pre_boot.source.err || rc=$?
  [[ $rc -eq 0 ]]
}

test_calls_require_root() {
  # pre-boot.sh must actually invoke require_root (the root gate).
  # Guard on existence first so a missing file fails (rc=1) rather than
  # leaking grep's "error" exit code (rc=2), which the runner treats as SKIP.
  [[ -f "$PRE_BOOT_SH" ]] || return 1
  grep -q 'require_root' "$PRE_BOOT_SH" || return 1
}

test_bash_n() {
  local rc=0
  bash -n "$PRE_BOOT_SH" >/dev/null 2>&1 || rc=$?
  [[ $rc -eq 0 ]]
}

test_shellcheck() {
  skip_if_missing shellcheck && return 2
  local rc=0
  shellcheck "$PRE_BOOT_SH" >/tmp/opencode/test_pre_boot.shellcheck.out 2>&1 || rc=$?
  if [[ $rc -ne 0 ]]; then
    cat /tmp/opencode/test_pre_boot.shellcheck.out >&2
  fi
  [[ $rc -eq 0 ]]
}

test_require_root_gate() {
  # Execute directly as non-root; require_root must die with "must run as root".
  local out rc=0
  out=$(bash "$PRE_BOOT_SH" 2>&1) || rc=$?
  [[ $rc -eq 1 ]] || return 1
  assert_contains "$out" "must run as root" \
    "pre-boot.sh should say must run as root" || return 1
}

# --- run ---------------------------------------------------------------------

run_test "scripts/pre-boot.sh exists" test_module_exists
run_test "scripts/pre-boot.sh sources cleanly" test_module_sources_cleanly
run_test "pre-boot.sh calls require_root" test_calls_require_root
run_test "bash -n passes" test_bash_n
run_test "shellcheck passes" test_shellcheck
run_test "require_root gate (non-root, rc==1)" test_require_root_gate

printf '\n===== summary =====\n'
printf 'tests: %d  passed: %d  failed: %d  skipped: %d\n' \
  "$TESTS" "$PASS" "$FAIL" "$SKIP"
if [[ $FAIL -eq 0 ]]; then
  printf 'RESULT: ALL TESTS PASSED\n'
  exit 0
else
  printf 'RESULT: %d TEST(S) FAILED\n' "$FAIL"
  exit 1
fi
