#!/usr/bin/env bash
# shellcheck disable=SC2329
# tests/test_session_capture.sh — bash tests for session_capture.sh.
# Deliberately no `set -e`: a failing assertion must not abort the runner.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CAPTURE_SH="$REPO_ROOT/hypr/.config/hypr/scripts/session_capture.sh"
ORIG_PATH="$PATH"

PASS=0
FAIL=0
SKIP=0
TESTS=0
TMP=""
CAPTURE_PID=""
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

assert_not_contains() {
  local haystack="$1" needle="$2" msg="${3:-}"
  if [[ "$haystack" != *"$needle"* ]]; then
    return 0
  fi
  printf '  expected NOT to contain [%s]%s\n%s\n' "$needle" "${msg:+ — $msg}" "$haystack" >&2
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

setup_capture_env() {
  TMP=$(mktemp -d)
  export XDG_STATE_HOME="$TMP/state"
  export HOME="$TMP/home"
  export XDG_DATA_HOME="$TMP/data"
  export XDG_DATA_DIRS="$TMP/sysdata"
  export XDG_RUNTIME_DIR="$TMP/runtime"
  export HYPRLAND_INSTANCE_SIGNATURE="test-signature"
  export SESSION_DEBOUNCE_SECONDS=0.2
  export FAKE_EVENTS="$TMP/events.txt"
  export FAKE_CLIENTS="$TMP/clients.json"
  export FAKE_MONITORS="$TMP/monitors.json"
  export FAKE_ACTIVE="$TMP/active.json"
  export FAKE_GDBUS_LINES="$TMP/gdbus-lines.txt"
  export FAKE_INHIBIT_LOG="$TMP/inhibit.log"
  SNAPSHOT="$XDG_STATE_HOME/hyprland-session/snapshot.json"
  mkdir -p "$XDG_DATA_HOME/applications" "$XDG_DATA_DIRS" \
    "$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE" "$HOME"

  cat >"$XDG_DATA_HOME/applications/firefox.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Firefox
StartupWMClass=Navigator
Exec=firefox
EOF

  cat >"$FAKE_CLIENTS" <<'EOF'
[
  {
    "address": "0x111",
    "class": "Navigator",
    "title": "SECRET-TITLE-SENTINEL",
    "pid": 9876,
    "cmdline": "firefox --private-window",
    "workspace": {"id": 3, "name": "3"},
    "monitor": 2,
    "floating": true,
    "fullscreen": 0,
    "at": [2020, 100],
    "size": [960, 540]
  },
  {
    "address": "0x222",
    "class": "UnknownApp",
    "title": "SECRET-TITLE-2",
    "pid": 1234,
    "workspace": {"id": 3, "name": "3"},
    "monitor": 2,
    "floating": false,
    "fullscreen": 0
  }
]
EOF
  cat >"$FAKE_MONITORS" <<'EOF'
[{"id": 2, "name": "DP-2", "x": 1920, "y": 0, "width": 1920, "height": 1080, "focused": true}]
EOF
  printf '%s\n' '{"id": 3, "name": "3"}' >"$FAKE_ACTIVE"
  printf 'openwindow>>0x111,Navigator\n' >"$FAKE_EVENTS"
  : >"$FAKE_GDBUS_LINES"
  : >"$FAKE_INHIBIT_LOG"

  local fake_bin="$TMP/fake-bin"
  mkdir -p "$fake_bin"
  cat >"$fake_bin/hyprctl" <<'EOF'
#!/usr/bin/env bash
query="${@: -1}"
case "$query" in
  clients) cat "$FAKE_CLIENTS" ;;
  monitors) cat "$FAKE_MONITORS" ;;
  activeworkspace) cat "$FAKE_ACTIVE" ;;
  *) printf '[]\n' ;;
esac
EOF
  cat >"$fake_bin/nc" <<'EOF'
#!/usr/bin/env bash
cat "$FAKE_EVENTS"
sleep 30
EOF
  cat >"$fake_bin/gdbus" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  monitor)
    if [[ -s "$FAKE_GDBUS_LINES" ]]; then
      while IFS=$'\t' read -r delay line || [[ -n "${delay:-}" ]]; do
        sleep "$delay"
        [[ -n "${line:-}" ]] && printf '%s\n' "$line"
      done <"$FAKE_GDBUS_LINES"
    fi
    sleep 30
    ;;
  call)
    printf '(<uint64 5000000>,)\n'
    ;;
  *) exit 0 ;;
esac
EOF
  cat >"$fake_bin/systemd-inhibit" <<'EOF'
#!/usr/bin/env bash
printf 'inhibit\n' >>"$FAKE_INHIBIT_LOG"
exec sleep 30
EOF
  chmod +x "$fake_bin"/*
  export PATH="$fake_bin:$ORIG_PATH"
}

start_capture() {
  CAPTURE_PID=""
  "$CAPTURE_SH" >"$TMP/capture.log" 2>&1 &
  CAPTURE_PID=$!
}

stop_capture() {
  if [[ -n "${CAPTURE_PID:-}" ]] && kill -0 "$CAPTURE_PID" 2>/dev/null; then
    kill -TERM "$CAPTURE_PID" 2>/dev/null || true
    local i=0
    while kill -0 "$CAPTURE_PID" 2>/dev/null && [[ $i -lt 50 ]]; do
      sleep 0.1
      i=$((i + 1))
    done
    if kill -0 "$CAPTURE_PID" 2>/dev/null; then
      kill -KILL "$CAPTURE_PID" 2>/dev/null || true
    fi
    wait "$CAPTURE_PID" 2>/dev/null || true
  fi
  CAPTURE_PID=""
}

cleanup_tmp() {
  stop_capture
  [[ -n "${TMP:-}" && -d "${TMP:-}" ]] && rm -rf "$TMP"
}

wait_for_eligible() {
  local expected="$1" waited=0
  while [[ $waited -lt 50 ]]; do
    if [[ -f "$SNAPSHOT" ]] && [[ "$(jq -r 'if .eligible == true then "true" elif .eligible == false then "false" else "missing" end' "$SNAPSHOT" 2>/dev/null)" == "$expected" ]]; then
      return 0
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  return 1
}

test_debounce_write_private_and_no_private_data() {
  setup_capture_env
  trap cleanup_tmp EXIT
  start_capture
  wait_for_eligible false || { printf '  snapshot never became eligible=false\n'; cat "$TMP/capture.log" >&2; return 1; }
  local content dir_mode file_mode
  content=$(cat "$SNAPSHOT")
  file_mode=$(stat -c %a "$SNAPSHOT")
  dir_mode=$(stat -c %a "$(dirname "$SNAPSHOT")")
  stop_capture

  assert_eq "$file_mode" 600 "snapshot mode" || return 1
  assert_eq "$dir_mode" 700 "snapshot dir mode" || return 1
  assert_eq "$(jq -r '.version' <<<"$content")" 1 "version" || return 1
  assert_eq "$(jq -r '.eligible' <<<"$content")" false "eligible" || return 1
  assert_eq "$(jq -r '.clients | length' <<<"$content")" 1 "client count" || return 1
  assert_eq "$(jq -r '.clients[0].desktopId' <<<"$content")" "firefox.desktop" "desktopId" || return 1
  assert_eq "$(jq -r '.clients[0].monitor' <<<"$content")" "DP-2" "monitor" || return 1
  assert_eq "$(jq -r '.clients[0].floating' <<<"$content")" true "floating" || return 1
  assert_eq "$(jq -r '.clients[0].geometry.width' <<<"$content")" 0.5 "geometry width" || return 1
  assert_eq "$(jq -r '.activeWorkspace.name' <<<"$content")" 3 "active workspace" || return 1
  assert_not_contains "$content" "SECRET-TITLE-SENTINEL" "title leaked" || return 1
  assert_not_contains "$content" "SECRET-TITLE-2" "title 2 leaked" || return 1
  assert_not_contains "$content" "--private-window" "cmdline leaked" || return 1
  assert_not_contains "$content" "9876" "pid leaked" || return 1
  return 0
}

test_unknown_app_skipped_and_logged() {
  setup_capture_env
  trap cleanup_tmp EXIT
  start_capture
  wait_for_eligible false || return 1
  local content log_content
  content=$(cat "$SNAPSHOT")
  stop_capture
  log_content=$(cat "$TMP/capture.log")

  assert_eq "$(jq -r '.clients | length' <<<"$content")" 1 "only resolved client kept" || return 1
  assert_contains "$log_content" "unresolved app identity 'UnknownApp'" "unknown app logged" || return 1
  return 0
}

test_prepare_true_marks_eligible() {
  setup_capture_env
  trap cleanup_tmp EXIT
  : >"$FAKE_EVENTS"
  printf '0.4\t/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForShutdown (true,)\n' >"$FAKE_GDBUS_LINES"
  start_capture
  wait_for_eligible true || { printf '  snapshot never became eligible=true\n'; cat "$TMP/capture.log" >&2; return 1; }
  local content
  content=$(cat "$SNAPSHOT")
  stop_capture
  assert_eq "$(jq -r '.eligible' <<<"$content")" true "eligible after true" || return 1
  assert_eq "$(jq -r '.clients | length' <<<"$content")" 1 "clients after true" || return 1
  return 0
}

test_false_after_true_clears_eligibility() {
  setup_capture_env
  trap cleanup_tmp EXIT
  : >"$FAKE_EVENTS"
  {
    printf '0.3\t/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForShutdown (true,)\n'
    printf '1.0\t/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForShutdown (false,)\n'
  } >"$FAKE_GDBUS_LINES"
  start_capture
  wait_for_eligible true || return 1
  wait_for_eligible false || { printf '  snapshot never cleared after false\n'; cat "$TMP/capture.log" >&2; return 1; }
  local content
  content=$(cat "$SNAPSHOT")
  stop_capture
  assert_eq "$(jq -r '.eligible' <<<"$content")" false "eligible after false" || return 1
  return 0
}

test_invalid_existing_snapshot_cleared_at_startup() {
  setup_capture_env
  trap cleanup_tmp EXIT
  mkdir -p "$(dirname "$SNAPSHOT")"
  printf 'not-json' >"$SNAPSHOT"
  : >"$FAKE_EVENTS"
  start_capture
  sleep 1
  local exists=0
  [[ -e "$SNAPSHOT" ]] && exists=1
  stop_capture
  assert_eq "$exists" 0 "invalid snapshot removed at startup" || return 1
  return 0
}

test_valid_existing_snapshot_cleared_at_startup() {
  setup_capture_env
  trap cleanup_tmp EXIT
  mkdir -p "$(dirname "$SNAPSHOT")"
  printf '%s\n' '{"version":1,"eligible":true,"capturedAt":"2026-12-12T00:00:00+00:00","activeWorkspace":{"id":1,"name":"1"},"clients":[]}' >"$SNAPSHOT"
  : >"$FAKE_EVENTS"
  start_capture
  sleep 1
  local eligible="missing"
  [[ -f "$SNAPSHOT" ]] && eligible=$(jq -r '.eligible' "$SNAPSHOT")
  stop_capture
  assert_eq "$eligible" false "valid snapshot eligibility cleared at startup" || return 1
  return 0
}

test_producer_death_logged_and_restarted() {
  setup_capture_env
  trap cleanup_tmp EXIT
  local fake_bin="$TMP/fake-bin"
  export FAKE_GDBUS_COUNT="$TMP/gdbus-count"
  printf '0' >"$FAKE_GDBUS_COUNT"
  cat >"$fake_bin/gdbus" <<'EOF'
#!/usr/bin/env bash
count=0
[[ -f "$FAKE_GDBUS_COUNT" ]] && count=$(cat "$FAKE_GDBUS_COUNT")
printf '%s' $((count + 1)) >"$FAKE_GDBUS_COUNT"
printf 'fake gdbus boom\n' >&2
exit 1
EOF
  chmod +x "$fake_bin/gdbus"
  start_capture
  wait_for_eligible false || { printf '  events were not processed while gdbus died\n'; cat "$TMP/capture.log" >&2; return 1; }
  local count=0 waited=0
  while [[ $waited -lt 50 ]]; do
    count=$(cat "$FAKE_GDBUS_COUNT")
    [[ "$count" -ge 2 ]] && break
    sleep 0.1
    waited=$((waited + 1))
  done
  local log_content
  log_content=$(cat "$TMP/capture.log")
  stop_capture
  [[ "$count" -ge 2 ]] || { printf '  gdbus was not restarted (count=%s)\n' "$count" >&2; return 1; }
  assert_contains "$log_content" "logind monitor producer exited" "gdbus death logged" || return 1
  assert_contains "$log_content" "fake gdbus boom" "producer stderr not discarded" || return 1
  return 0
}

test_failed_final_save_stays_ineligible() {
  setup_capture_env
  trap cleanup_tmp EXIT
  local fake_bin="$TMP/fake-bin"
  cat >"$fake_bin/hyprctl" <<'EOF'
#!/usr/bin/env bash
query="${@: -1}"
case "$query" in
  clients) exit 1 ;;
  monitors) cat "$FAKE_MONITORS" ;;
  activeworkspace) cat "$FAKE_ACTIVE" ;;
  *) printf '[]\n' ;;
esac
EOF
  chmod +x "$fake_bin/hyprctl"
  : >"$FAKE_EVENTS"
  printf '0.4\t/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForShutdown (true,)\n' >"$FAKE_GDBUS_LINES"
  start_capture
  local waited=0 found=0
  while [[ $waited -lt 50 ]]; do
    if grep -q "Could not save an eligible shutdown snapshot" "$TMP/capture.log" 2>/dev/null; then
      found=1
      break
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  local state="absent" log_content
  [[ -f "$SNAPSHOT" ]] && state=$(jq -r 'if .eligible == true then "true" else "false" end' "$SNAPSHOT" 2>/dev/null)
  log_content=$(cat "$TMP/capture.log")
  stop_capture
  assert_eq "$found" 1 "failed final save was logged" || return 1
  [[ "$state" != "true" ]] || { printf '  snapshot must not be eligible after failed save\n' >&2; return 1; }
  assert_contains "$log_content" "hyprctl -j clients failed" "clients failure logged" || return 1
  return 0
}

test_inhibitor_retry_on_debounced_capture() {
  setup_capture_env
  trap cleanup_tmp EXIT
  local fake_bin="$TMP/fake-bin"
  export FAKE_INHIBIT_COUNT="$TMP/inhibit-count"
  printf '0' >"$FAKE_INHIBIT_COUNT"
  cat >"$fake_bin/systemd-inhibit" <<'EOF'
#!/usr/bin/env bash
count=0
[[ -f "$FAKE_INHIBIT_COUNT" ]] && count=$(cat "$FAKE_INHIBIT_COUNT")
count=$((count + 1))
printf '%s' "$count" >"$FAKE_INHIBIT_COUNT"
if [[ $count -lt 2 ]]; then
  exit 1
fi
exec sleep 30
EOF
  chmod +x "$fake_bin/systemd-inhibit"
  start_capture
  wait_for_eligible false || return 1
  sleep 0.3
  local count
  count=$(cat "$FAKE_INHIBIT_COUNT")
  stop_capture
  [[ "$count" -ge 2 ]] || { printf '  inhibitor was not retried on debounced capture (count=%s)\n' "$count" >&2; return 1; }
  return 0
}

test_newline_in_class_no_forged_log_line() {
  setup_capture_env
  trap cleanup_tmp EXIT
  local evil_cls
  evil_cls=$(printf 'Evil\nFORGED-LINE')
  jq -n --arg cls "$evil_cls" '[{address:"0x999", class:$cls, workspace:{id:1, name:"1"}, monitor:2, floating:false, fullscreen:0}]' >"$FAKE_CLIENTS"
  start_capture
  wait_for_eligible false || return 1
  local log_content
  log_content=$(cat "$TMP/capture.log")
  local client_count
  client_count=$(jq -r '.clients | length' "$SNAPSHOT")
  stop_capture
  assert_eq "$client_count" 0 "evil-class client skipped" || return 1
  assert_contains "$log_content" "FORGED-LINE" "class value present in single log line" || return 1
  if grep -q '^FORGED-LINE' "$TMP/capture.log"; then
    printf '  newline in class forged a new log line\n' >&2
    return 1
  fi
  return 0
}

run_test "debounce write is private and excludes private data" test_debounce_write_private_and_no_private_data
run_test "unknown app is skipped and logged" test_unknown_app_skipped_and_logged
run_test "PrepareForShutdown true marks eligible" test_prepare_true_marks_eligible
run_test "PrepareForShutdown false after true clears eligibility" test_false_after_true_clears_eligibility
run_test "invalid existing snapshot cleared at startup" test_invalid_existing_snapshot_cleared_at_startup
run_test "valid existing snapshot cleared at startup" test_valid_existing_snapshot_cleared_at_startup
run_test "dead gdbus producer is logged and restarted, events still processed" test_producer_death_logged_and_restarted
run_test "failed final save stays ineligible" test_failed_final_save_stays_ineligible
run_test "inhibitor acquisition retried on debounced capture" test_inhibitor_retry_on_debounced_capture
run_test "newline in class does not forge a log line" test_newline_in_class_no_forged_log_line

printf '\n===== summary =====\n'
printf 'tests: %d  passed: %d  failed: %d  skipped: %d\n' "$TESTS" "$PASS" "$FAIL" "$SKIP"
if [[ $FAIL -eq 0 ]]; then
  printf 'RESULT: ALL TESTS PASSED\n'
  exit 0
else
  printf 'RESULT: %d TEST(S) FAILED\n' "$FAIL"
  exit 1
fi
