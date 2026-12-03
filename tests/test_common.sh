#!/usr/bin/env bash
# shellcheck disable=SC2329
# tests/test_common.sh
#
# TDD tests for scripts/common.sh (docs/PLAN.md task A1).
#
# These tests are written BEFORE the implementation exists, so they are
# expected to FAIL when first run. scripts/common.sh does not exist yet, so
# sourcing it fails and every helper is undefined.
#
# Plain bash only — no bats/shunit2. Run from the repo root:
#     bash tests/test_common.sh
#
# Prints PASS/SKIP/FAIL per test and a summary; exits non-zero if any test
# fails.

# Deliberately no `set -e`: a failing assertion must not abort the runner.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMMON_SH="$REPO_ROOT/scripts/common.sh"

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

# --- source the module under test -------------------------------------------

COMMON_SH_LOADED=0
if [[ -f "$COMMON_SH" ]]; then
  # shellcheck disable=SC1090,SC1091
  if source "$COMMON_SH" 2>/tmp/test_common.source.err; then
    COMMON_SH_LOADED=1
  else
    printf 'SETUP ERROR: failed to source %s\n' "$COMMON_SH" >&2
    cat /tmp/test_common.source.err >&2
  fi
else
  printf 'SETUP ERROR: %s does not exist (implementation not written yet)\n' \
    "$COMMON_SH" >&2
fi
# The module may enable `set -e` when sourced; disable it so the runner keeps
# executing every test.
set +euo pipefail 2>/dev/null || true

# --- tests -------------------------------------------------------------------

test_module_exists() {
  [[ -f "$COMMON_SH" ]]
}

test_module_sources_cleanly() {
  [[ $COMMON_SH_LOADED -eq 1 ]]
}

test_all_functions_defined() {
  local fn missing=0
  for fn in require_root require_user log_phase log_info log_warn log_error \
            die load_env pkg_installed svc_enabled stow_category file_differ; do
    if ! declare -f "$fn" >/dev/null 2>&1; then
      printf '  missing function: %s\n' "$fn" >&2
      missing=1
    fi
  done
  [[ $missing -eq 0 ]]
}

test_require_root_dies_when_not_root() {
  # Tests run as a non-root user (EUID=1000).
  local rc=0
  require_root >/dev/null 2>&1 || rc=$?
  assert_exit_code "$rc" 1 "require_root should exit 1 when not root" || return 1
}

test_require_root_stderr_message() {
  local out rc=0
  out=$(require_root 2>&1) || rc=$?
  assert_exit_code "$rc" 1 "require_root should exit 1" || return 1
  assert_contains "$out" "must run as root" \
    "require_root should say must run as root" || return 1
}

test_require_user_succeeds_when_not_root() {
  local rc=0
  require_user >/dev/null 2>&1 || rc=$?
  assert_exit_code "$rc" 0 "require_user should exit 0 when not root" || return 1
}

test_log_info_format() {
  local out rc=0
  out=$(log_info "hello info" 2>&1) || rc=$?
  assert_exit_code "$rc" 0 "log_info should exit 0" || return 1
  assert_matches "$out" \
    '\[[0-9]{2}:[0-9]{2}:[0-9]{2}\] \[INFO\] hello info' \
    "log_info should log [HH:MM:SS] [INFO] message" || return 1
}

test_log_warn_format() {
  local out rc=0
  out=$(log_warn "be careful" 2>&1) || rc=$?
  assert_exit_code "$rc" 0 "log_warn should exit 0" || return 1
  assert_matches "$out" \
    '\[[0-9]{2}:[0-9]{2}:[0-9]{2}\] \[WARN\] be careful' \
    "log_warn should log [HH:MM:SS] [WARN] message" || return 1
}

test_log_error_format() {
  local out rc=0
  out=$(log_error "something broke" 2>&1) || rc=$?
  assert_exit_code "$rc" 0 "log_error should exit 0" || return 1
  assert_matches "$out" \
    '\[[0-9]{2}:[0-9]{2}:[0-9]{2}\] \[ERROR\] something broke' \
    "log_error should log [HH:MM:SS] [ERROR] message" || return 1
}

test_log_phase_format() {
  local out rc=0
  out=$(log_phase "bootstrap" 2>&1) || rc=$?
  assert_exit_code "$rc" 0 "log_phase should exit 0" || return 1
  assert_matches "$out" \
    '\[[0-9]{2}:[0-9]{2}:[0-9]{2}\] \[PHASE\] bootstrap' \
    "log_phase should log [HH:MM:SS] [PHASE] name" || return 1
}

test_die_exits_one() {
  local rc=0
  die "die test" >/dev/null 2>&1 || rc=$?
  assert_exit_code "$rc" 1 "die should exit 1" || return 1
}

test_die_logs_message_and_level() {
  local out rc=0
  out=$(die "die test" 2>&1) || rc=$?
  assert_exit_code "$rc" 1 "die should exit 1" || return 1
  assert_contains "$out" "die test" "die should log the message" || return 1
  assert_contains "$out" "ERROR" "die should use ERROR level" || return 1
}

test_load_env_missing_file_warns() {
  local out rc=0
  out=$(load_env 2>&1) || rc=$?
  assert_exit_code "$rc" 0 "load_env should not die when .env missing" || return 1
  if [[ ! -f "$REPO_ROOT/scripts/.env" ]]; then
    assert_contains "$out" ".env" \
      "load_env should warn when scripts/.env is missing" || return 1
  fi
}

test_load_env_sources_file() {
  # Never clobber a real, user-owned scripts/.env.
  [[ -f "$REPO_ROOT/scripts/.env" ]] && return 2
  local target="$REPO_ROOT/scripts/.env"
  printf 'DOTENV_PROBE_VAR=probe-value\n' > "$target"
  local out rc=0
  out=$(load_env; printf '%s' "${DOTENV_PROBE_VAR:-}") || rc=$?
  rm -f "$target"
  assert_exit_code "$rc" 0 "load_env should exit 0" || return 1
  [[ "$out" == "probe-value" ]] || return 1
}

test_pkg_installed_finds_installed_pkg() {
  skip_if_missing pacman && return 2
  local rc=0
  pkg_installed bash 2>/dev/null || rc=$?
  assert_exit_code "$rc" 0 "pkg_installed bash should return 0" || return 1
}

test_pkg_installed_rejects_unknown_pkg() {
  skip_if_missing pacman && return 2
  local rc=0
  pkg_installed __dotfiles_nonexistent_pkg__ 2>/dev/null || rc=$?
  assert_exit_code "$rc" 1 \
    "pkg_installed unknown package should return 1" || return 1
}

test_svc_enabled_unknown_returns_one() {
  skip_if_missing systemctl && return 2
  local rc=0
  svc_enabled __dotfiles_nonexistent_service__ 2>/dev/null || rc=$?
  assert_exit_code "$rc" 1 \
    "svc_enabled unknown service should return 1" || return 1
}

test_svc_enabled_enabled_service_returns_zero() {
  skip_if_missing systemctl && return 2
  local svc
  svc=$(systemctl list-unit-files --state=enabled --no-pager --no-legend \
    2>/dev/null | awk '{print $1}' | head -1)
  [[ -n "$svc" ]] || return 2  # skip if no enabled service is detectable
  local rc=0
  svc_enabled "$svc" 2>/dev/null || rc=$?
  assert_exit_code "$rc" 0 "svc_enabled $svc should return 0" || return 1
}

test_stow_category_missing_category_warns_and_continues() {
  skip_if_missing stow && return 2
  local out rc=0
  out=$(stow_category __dotfiles_no_such_category__ 2>&1) || rc=$?
  assert_exit_code "$rc" 0 \
    "stow_category should warn and continue for a missing category" || return 1
  assert_contains "$out" "warn" \
    "stow_category should warn on a missing category" || return 1
}

test_file_differ_same_files() {
  local f1 f2 rc=0
  f1=$(mktemp)
  f2=$(mktemp)
  printf 'same content\n' > "$f1"
  printf 'same content\n' > "$f2"
  file_differ "$f1" "$f2" || rc=$?
  rm -f "$f1" "$f2"
  assert_exit_code "$rc" 1 \
    "identical files: file_differ should return 1" || return 1
}

test_file_differ_different_files() {
  local f1 f2 rc=0
  f1=$(mktemp)
  f2=$(mktemp)
  printf 'aaa\n' > "$f1"
  printf 'bbb\n' > "$f2"
  file_differ "$f1" "$f2" || rc=$?
  rm -f "$f1" "$f2"
  assert_exit_code "$rc" 0 \
    "different files: file_differ should return 0" || return 1
}

# --- run ---------------------------------------------------------------------

run_test "scripts/common.sh exists" test_module_exists
run_test "scripts/common.sh sources cleanly" test_module_sources_cleanly
run_test "all helpers are defined" test_all_functions_defined

run_test "require_root dies when not root" test_require_root_dies_when_not_root
run_test "require_root prints must-run-as-root" test_require_root_stderr_message
run_test "require_user succeeds when not root" test_require_user_succeeds_when_not_root

run_test "log_info format" test_log_info_format
run_test "log_warn format" test_log_warn_format
run_test "log_error format" test_log_error_format
run_test "log_phase format" test_log_phase_format

run_test "die exits 1" test_die_exits_one
run_test "die logs message and ERROR level" test_die_logs_message_and_level

run_test "load_env warns when .env missing" test_load_env_missing_file_warns
run_test "load_env sources scripts/.env" test_load_env_sources_file

run_test "pkg_installed finds installed pkg" test_pkg_installed_finds_installed_pkg
run_test "pkg_installed rejects unknown pkg" test_pkg_installed_rejects_unknown_pkg

run_test "svc_enabled unknown returns 1" test_svc_enabled_unknown_returns_one
run_test "svc_enabled enabled service returns 0" \
  test_svc_enabled_enabled_service_returns_zero

run_test "stow_category missing category warns and continues" \
  test_stow_category_missing_category_warns_and_continues

run_test "file_differ same files returns 1" test_file_differ_same_files
run_test "file_differ different files returns 0" test_file_differ_different_files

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
