#!/usr/bin/env bash
# shellcheck disable=SC2329
# tests/test_session_restore.sh — bash tests for session_restore.sh.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESTORE_SH="$REPO_ROOT/hypr/.config/hypr/scripts/session_restore.sh"
ORIG_PATH="$PATH"

PASS=0
FAIL=0
SKIP=0
TESTS=0
TMP=""
SNAPSHOT=""

assert_eq() {
  local actual="$1" expected="$2" msg="${3:-}"
  if [[ "$actual" == "$expected" ]]; then
    return 0
  fi
  printf '  expected [%s] got [%s]%s\n' "$expected" "$actual" "${msg:+ — $msg}" >&2
  return 1
}

assert_contains() {
  local haystack="$1" needle="$2" msg="${3:-}"
  if [[ "$haystack" == *"$needle"* ]]; then
    return 0
  fi
  printf '  expected to contain [%s]%s\n%s\n' "$needle" "${msg:+ — $msg}" "$haystack" >&2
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

setup_restore_env() {
  TMP=$(mktemp -d)
  export XDG_STATE_HOME="$TMP/state"
  export HOME="$TMP/home"
  export XDG_DATA_HOME="$TMP/data"
  export XDG_DATA_DIRS="$TMP/sysdata"
  export SESSION_RESTORE_WAIT_SECONDS=2
  export FAKE_CLIENTS_STATE="$TMP/clients-state.json"
  export FAKE_MONITORS="$TMP/monitors.json"
  export FAKE_DISPATCH_LOG="$TMP/dispatch.log"
  export FAKE_LAUNCH_LOG="$TMP/launch.log"
  export FAKE_ELIGIBLE_LOG="$TMP/eligible-at-launch.log"
  SNAPSHOT="$XDG_STATE_HOME/hyprland-session/snapshot.json"
  mkdir -p "$XDG_DATA_HOME/applications" "$XDG_DATA_DIRS" "$(dirname "$SNAPSHOT")" "$HOME"
  printf '[]\n' >"$FAKE_CLIENTS_STATE"
  printf '%s\n' '[{"id":0,"name":"DP-2","x":0,"y":0,"width":2560,"height":1440,"focused":true}]' >"$FAKE_MONITORS"
  : >"$FAKE_DISPATCH_LOG"
  : >"$FAKE_LAUNCH_LOG"
  : >"$FAKE_ELIGIBLE_LOG"

  local fake_bin="$TMP/fake-bin"
  mkdir -p "$fake_bin"
  cat >"$fake_bin/hyprctl" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "dispatch" ]]; then
  printf '%s\n' "$2" >>"$FAKE_DISPATCH_LOG"
  exit 0
fi
query="${@: -1}"
case "$query" in
  clients) cat "$FAKE_CLIENTS_STATE" ;;
  monitors) cat "$FAKE_MONITORS" ;;
  *) printf '[]\n' ;;
esac
EOF
  cat >"$fake_bin/gtk-launch" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$1" >>"$FAKE_LAUNCH_LOG"
jq -r '.eligible' "$XDG_STATE_HOME/hyprland-session/snapshot.json" >>"$FAKE_ELIGIBLE_LOG" 2>/dev/null || printf 'missing\n' >>"$FAKE_ELIGIBLE_LOG"
count=$(jq 'length' "$FAKE_CLIENTS_STATE")
addr=$(printf '0x%x' $((0x1000 + count)))
tmp_state="$FAKE_CLIENTS_STATE.tmp.$$"
jq --arg a "$addr" --arg c "$1" '. + [{address:$a, class:$c, initialClass:$c, monitor:0, floating:false, fullscreen:0, workspace:{id:1, name:"1"}}]' "$FAKE_CLIENTS_STATE" >"$tmp_state" && mv "$tmp_state" "$FAKE_CLIENTS_STATE"
exit 0
EOF
  chmod +x "$fake_bin"/*
  export PATH="$fake_bin:$ORIG_PATH"
}

write_desktop() {
  local name="$1"
  cat >"$XDG_DATA_HOME/applications/$name" <<EOF
[Desktop Entry]
Type=Application
Name=$name
Exec=$name
EOF
}

cleanup_tmp() {
  [[ -n "${TMP:-}" && -d "${TMP:-}" ]] && rm -rf "$TMP"
}

run_restore() {
  "$RESTORE_SH" >"$TMP/restore.log" 2>&1
}

test_consume_before_launch_and_placement() {
  setup_restore_env
  trap cleanup_tmp EXIT
  write_desktop firefox.desktop
  cat >"$SNAPSHOT" <<'EOF'
{"version":1,"eligible":true,"capturedAt":"2026-12-12T00:00:00+00:00","activeWorkspace":{"id":3,"name":"3"},"clients":[{"desktopId":"firefox.desktop","workspace":{"id":3,"name":"3"},"monitor":"DP-2","floating":true,"fullscreen":true,"geometry":{"x":0.25,"y":0.1,"width":0.5,"height":0.5}}]}
EOF
  run_restore
  local rc=$?
  local dispatch_log eligible_at_launch after_eligible
  dispatch_log=$(cat "$FAKE_DISPATCH_LOG")
  eligible_at_launch=$(cat "$FAKE_ELIGIBLE_LOG")
  after_eligible=$(jq -r '.eligible' "$SNAPSHOT")

  assert_eq "$rc" 0 "restore exit code" || return 1
  assert_eq "$eligible_at_launch" false "eligible seen by launcher" || return 1
  assert_eq "$after_eligible" false "eligible consumed in snapshot" || return 1
  assert_contains "$dispatch_log" 'hl.dsp.window.move({ window = "address:0x1000", workspace = "3", follow = false })' "window workspace move" || return 1
  assert_contains "$dispatch_log" 'hl.dsp.workspace.move({ workspace = "3", monitor = "DP-2" })' "workspace monitor move" || return 1
  assert_contains "$dispatch_log" 'hl.dsp.window.float({ window = "address:0x1000", action = "enable" })' "float enable" || return 1
  assert_contains "$dispatch_log" 'hl.dsp.window.fullscreen({ window = "address:0x1000", action = "set", mode = "fullscreen" })' "fullscreen set" || return 1
  assert_contains "$dispatch_log" 'hl.dsp.window.resize({ window = "address:0x1000", x = 1280, y = 720 })' "resize" || return 1
  assert_contains "$dispatch_log" 'hl.dsp.window.move({ window = "address:0x1000", x = 640, y = 144 })' "geometry move" || return 1
  assert_contains "$dispatch_log" 'hl.dsp.focus({ workspace = "3" })' "focus active workspace" || return 1

  local resize_line move_line
  resize_line=$(grep -n 'hl.dsp.window.resize' "$FAKE_DISPATCH_LOG" | head -1 | cut -d: -f1)
  move_line=$(grep -n 'hl.dsp.window.move({ window = "address:0x1000", x = 640' "$FAKE_DISPATCH_LOG" | head -1 | cut -d: -f1)
  [[ -n "$resize_line" && -n "$move_line" && $resize_line -lt $move_line ]] || { printf '  resize must precede geometry move (resize=%s move=%s)\n' "$resize_line" "$move_line" >&2; return 1; }
  return 0
}

test_missing_desktop_skipped_others_restored() {
  setup_restore_env
  trap cleanup_tmp EXIT
  write_desktop firefox.desktop
  cat >"$SNAPSHOT" <<'EOF'
{"version":1,"eligible":true,"capturedAt":"2026-12-12T00:00:00+00:00","activeWorkspace":{"id":2,"name":"2"},"clients":[{"desktopId":"missing.desktop","workspace":{"id":2,"name":"2"},"monitor":"DP-2","floating":false,"fullscreen":false},{"desktopId":"firefox.desktop","workspace":{"id":2,"name":"2"},"monitor":"DP-2","floating":false,"fullscreen":false}]}
EOF
  run_restore
  local rc=$?
  local launches log_content
  launches=$(cat "$FAKE_LAUNCH_LOG")
  log_content=$(cat "$TMP/restore.log")
  assert_eq "$rc" 0 "restore exit code with missing entry" || return 1
  assert_eq "$launches" firefox "only firefox launched" || return 1
  assert_contains "$log_content" "missing.desktop" "missing entry logged" || return 1
  assert_contains "$(cat "$FAKE_DISPATCH_LOG")" 'hl.dsp.focus({ workspace = "2" })' "focus still happens" || return 1
  return 0
}

test_unsupported_version_no_launches() {
  setup_restore_env
  trap cleanup_tmp EXIT
  write_desktop firefox.desktop
  printf '%s\n' '{"version":99,"eligible":true,"clients":[{"desktopId":"firefox.desktop","floating":false,"fullscreen":false}]}' >"$SNAPSHOT"
  run_restore
  local rc=$?
  assert_eq "$rc" 0 "restore exit code for unsupported version" || return 1
  assert_eq "$(cat "$FAKE_LAUNCH_LOG")" "" "no launches for unsupported version" || return 1
  assert_eq "$(cat "$FAKE_DISPATCH_LOG")" "" "no dispatches for unsupported version" || return 1
  return 0
}

test_geometry_fallback_when_monitor_absent() {
  setup_restore_env
  trap cleanup_tmp EXIT
  write_desktop firefox.desktop
  printf '%s\n' '[{"id":0,"name":"HDMI-1","x":100,"y":50,"width":1000,"height":500,"focused":true}]' >"$FAKE_MONITORS"
  cat >"$SNAPSHOT" <<'EOF'
{"version":1,"eligible":true,"capturedAt":"2026-12-12T00:00:00+00:00","activeWorkspace":{"id":2,"name":"2"},"clients":[{"desktopId":"firefox.desktop","workspace":{"id":2,"name":"2"},"monitor":"DP-ABSENT","floating":true,"fullscreen":false,"geometry":{"x":0.1,"y":0.2,"width":0.5,"height":0.4}}]}
EOF
  run_restore
  local rc=$?
  local dispatch_log
  dispatch_log=$(cat "$FAKE_DISPATCH_LOG")
  assert_eq "$rc" 0 "restore exit code for fallback geometry" || return 1
  assert_contains "$dispatch_log" 'hl.dsp.window.resize({ window = "address:0x1000", x = 500, y = 200 })' "fallback resize" || return 1
  assert_contains "$dispatch_log" 'hl.dsp.window.move({ window = "address:0x1000", x = 200, y = 150 })' "fallback geometry move" || return 1
  return 0
}

test_existing_window_used_without_launch() {
  setup_restore_env
  trap cleanup_tmp EXIT
  write_desktop firefox.desktop
  printf '%s\n' '[{"address":"0xabc","class":"firefox","initialClass":"firefox","monitor":0,"floating":false,"fullscreen":0,"workspace":{"id":1,"name":"1"}}]' >"$FAKE_CLIENTS_STATE"
  cat >"$SNAPSHOT" <<'EOF'
{"version":1,"eligible":true,"capturedAt":"2026-12-12T00:00:00+00:00","activeWorkspace":{"id":2,"name":"2"},"clients":[{"desktopId":"firefox.desktop","workspace":{"id":2,"name":"2"},"monitor":"DP-2","floating":false,"fullscreen":false}]}
EOF
  run_restore
  local rc=$?
  assert_eq "$rc" 0 "restore exit code with existing window" || return 1
  assert_eq "$(cat "$FAKE_LAUNCH_LOG")" "" "no launch when window exists" || return 1
  assert_contains "$(cat "$FAKE_DISPATCH_LOG")" 'hl.dsp.window.move({ window = "address:0xabc", workspace = "2", follow = false })' "existing window moved" || return 1
  return 0
}

run_test "consume before launch and placement (resize before move)" test_consume_before_launch_and_placement
run_test "missing desktop entry skipped, others restored" test_missing_desktop_skipped_others_restored
run_test "unsupported version makes no launches" test_unsupported_version_no_launches
run_test "geometry falls back when monitor name absent" test_geometry_fallback_when_monitor_absent
run_test "existing window used without launch" test_existing_window_used_without_launch

printf '\n===== summary =====\n'
printf 'tests: %d  passed: %d  failed: %d  skipped: %d\n' "$TESTS" "$PASS" "$FAIL" "$SKIP"
if [[ $FAIL -eq 0 ]]; then
  printf 'RESULT: ALL TESTS PASSED\n'
  exit 0
else
  printf 'RESULT: %d TEST(S) FAILED\n' "$FAIL"
  exit 1
fi
