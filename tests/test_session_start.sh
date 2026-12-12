#!/usr/bin/env bash
# shellcheck disable=SC2329
# tests/test_session_start.sh — bash tests for session_start.sh and autostart.lua.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
START_SH="$REPO_ROOT/hypr/.config/hypr/scripts/session_start.sh"
AUTOSTART_LUA="$REPO_ROOT/hypr/.config/hypr/hyprland/autostart.lua"
ORIG_PATH="$PATH"

PASS=0
FAIL=0
SKIP=0
TESTS=0
TMP=""

assert_eq() {
  local actual="$1" expected="$2" msg="${3:-}"
  if [[ "$actual" == "$expected" ]]; then
    return 0
  fi
  printf '  expected [%s] got [%s]%s\n' "$expected" "$actual" "${msg:+ — $msg}" >&2
  return 1
}

run_test() {
  local name="$1"; shift
  TESTS=$((TESTS + 1))
  local out rc=0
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

setup_start_env() {
  export SESSION_KEEP_PATH=1
  TMP=$(mktemp -d)
  export FAKE_COUNTER="$TMP/counter"
  export ORDER_LOG="$TMP/order.log"
  printf '0' >"$FAKE_COUNTER"
  : >"$ORDER_LOG"
  local fake_bin="$TMP/fake-bin"
  local scripts_dir="$TMP/scripts"
  mkdir -p "$fake_bin" "$scripts_dir"
  cp "$START_SH" "$scripts_dir/session_start.sh"
  chmod +x "$scripts_dir/session_start.sh"
  cat >"$scripts_dir/session_restore.sh" <<'EOF'
#!/usr/bin/env bash
printf 'restore\n' >>"$ORDER_LOG"
exit 0
EOF
  cat >"$scripts_dir/session_capture.sh" <<'EOF'
#!/usr/bin/env bash
printf 'capture\n' >>"$ORDER_LOG"
exit 0
EOF
  chmod +x "$scripts_dir/session_restore.sh" "$scripts_dir/session_capture.sh"
  cat >"$fake_bin/hyprctl" <<'EOF'
#!/usr/bin/env bash
count=0
[[ -f "$FAKE_COUNTER" ]] && count=$(cat "$FAKE_COUNTER")
count=$((count + 1))
printf '%s' "$count" >"$FAKE_COUNTER"
if [[ "${FAKE_HYPRCTL_ALWAYS_FAIL:-0}" == "1" ]]; then
  exit 1
fi
if [[ $count -lt 3 ]]; then
  exit 1
fi
printf '[]\n'
exit 0
EOF
  chmod +x "$fake_bin/hyprctl"
  export PATH="$fake_bin:$ORIG_PATH"
}

cleanup_tmp() {
  [[ -n "${TMP:-}" && -d "${TMP:-}" ]] && rm -rf "$TMP"
}

test_waits_for_ipc_then_restore_then_capture() {
  setup_start_env
  trap cleanup_tmp EXIT
  export FAKE_HYPRCTL_ALWAYS_FAIL=0
  local rc=0
  SESSION_IPC_TIMEOUT_SECONDS=5 SESSION_IPC_INTERVAL_SECONDS=0.05 "$TMP/scripts/session_start.sh" >"$TMP/start.log" 2>&1 || rc=$?
  local order counter
  order=$(cat "$ORDER_LOG")
  counter=$(cat "$FAKE_COUNTER")
  assert_eq "$rc" 0 "start exit code after IPC succeeds" || return 1
  assert_eq "$counter" 3 "hyprctl attempts before success" || return 1
  assert_eq "$order" "$(printf 'restore\ncapture')" "restore ran before capture exec" || return 1
  return 0
}

test_ipc_timeout_runs_neither_stub() {
  setup_start_env
  trap cleanup_tmp EXIT
  export FAKE_HYPRCTL_ALWAYS_FAIL=1
  local rc=0
  SESSION_IPC_TIMEOUT_SECONDS=0 SESSION_IPC_INTERVAL_SECONDS=0.05 "$TMP/scripts/session_start.sh" >"$TMP/start.log" 2>&1 || rc=$?
  local order counter
  order=$(cat "$ORDER_LOG")
  counter=$(cat "$FAKE_COUNTER")
  assert_eq "$rc" 1 "start exit code on IPC timeout" || return 1
  assert_eq "$order" "" "neither stub ran on timeout" || return 1
  if [[ "$counter" -lt 1 ]]; then
    printf '  expected at least one hyprctl attempt, got counter=%s\n' "$counter" >&2
    return 1
  fi
  return 0
}

test_autostart_lua_commands() {
  command -v lua >/dev/null 2>&1 || return 2
  TMP=$(mktemp -d)
  trap cleanup_tmp EXIT
  cat >"$TMP/harness.lua" <<'EOF'
package.preload["hyprland.programs"] = function()
    return {
        file_manager = "file-manager",
        hypridle = "hypridle",
        kanshi = "kanshi",
        polkit_kde = "polkit",
        swaync = "notifications",
        wl_paste_image = "paste-image",
        wl_paste_text = "paste-text",
        awww_daemon = "wallpaper",
        waybar = "waybar",
    }
end
local commands = {}
hl = {
    on = function(event, callback)
        assert(event == "hyprland.start")
        callback()
    end,
    exec_cmd = function(command)
        table.insert(commands, command)
    end,
}
dofile(os.getenv("AUTOSTART_PATH"))
assert(#commands == 10)
assert(commands[1] == "file-manager")
assert(commands[10] == "~/.config/hypr/scripts/session_start.sh")
EOF
  local rc=0
  AUTOSTART_PATH="$AUTOSTART_LUA" lua "$TMP/harness.lua" >"$TMP/lua.log" 2>&1 || rc=$?
  assert_eq "$rc" 0 "lua autostart harness" || { cat "$TMP/lua.log" >&2; return 1; }
  return 0
}

run_test "waits for IPC, runs restore, then execs capture" test_waits_for_ipc_then_restore_then_capture
run_test "IPC timeout runs neither restore nor capture" test_ipc_timeout_runs_neither_stub
run_test "autostart.lua keeps 10 commands ending with session_start.sh" test_autostart_lua_commands

printf '\n===== summary =====\n'
printf 'tests: %d  passed: %d  failed: %d  skipped: %d\n' "$TESTS" "$PASS" "$FAIL" "$SKIP"
if [[ $FAIL -eq 0 ]]; then
  printf 'RESULT: ALL TESTS PASSED\n'
  exit 0
else
  printf 'RESULT: %d TEST(S) FAILED\n' "$FAIL"
  exit 1
fi
