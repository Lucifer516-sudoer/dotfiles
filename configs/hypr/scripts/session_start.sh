#!/usr/bin/env bash
# Wait for Hyprland IPC, restore the prior session, then start capture.
set -uo pipefail

log_msg() {
  local level="$1"
  shift
  local msg
  msg=$(printf '%s' "$*" | tr -d '\001-\037\177')
  printf '%s %s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$msg" >&2
}
log_info() { log_msg INFO "$@"; }
log_warn() { log_msg WARN "$@"; }
log_error() { log_msg ERROR "$@"; }

now_epoch() { date +%s.%N; }

valid_seconds() {
  [[ "${1:-}" =~ ^[0-9]+(\.[0-9]+)?$ ]]
}

main() {
  if [[ -z "${SESSION_KEEP_PATH:-}" ]]; then
    export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/bin
  fi
  local scripts_dir=""
  local source_path="${BASH_SOURCE[0]}"
  if command -v readlink >/dev/null 2>&1; then
    scripts_dir=$(dirname "$(readlink -f "$source_path")")
  else
    scripts_dir=$(cd "$(dirname "$source_path")" && pwd)
  fi

  local timeout_seconds="${SESSION_IPC_TIMEOUT_SECONDS:-10}"
  local interval_seconds="${SESSION_IPC_INTERVAL_SECONDS:-0.2}"
  if ! valid_seconds "$timeout_seconds"; then
    log_warn "Invalid SESSION_IPC_TIMEOUT_SECONDS '$timeout_seconds'; using 10"
    timeout_seconds=10
  fi
  if ! valid_seconds "$interval_seconds"; then
    log_warn "Invalid SESSION_IPC_INTERVAL_SECONDS '$interval_seconds'; using 0.2"
    interval_seconds=0.2
  fi

  local deadline now_val remaining sleep_arg
  deadline=$(awk -v now="$(now_epoch)" -v t="$timeout_seconds" 'BEGIN{printf "%.6f", now + t}')
  while true; do
    if timeout 2 hyprctl -j clients >/dev/null 2>&1; then
      break
    fi
    now_val=$(now_epoch)
    if awk -v now="$now_val" -v dl="$deadline" 'BEGIN{exit !(now >= dl)}'; then
      log_error "Timed out waiting for Hyprland IPC"
      return 1
    fi
    remaining=$(awk -v now="$now_val" -v dl="$deadline" -v interval="$interval_seconds" 'BEGIN{r = dl - now; print (interval > 0 && interval < r ? interval : (r > 0 ? r : 0))}')
    sleep_arg="$remaining"
    if awk -v v="$sleep_arg" 'BEGIN{exit !(v > 0)}'; then
      sleep "$sleep_arg" 2>/dev/null || sleep 0.2
    fi
    # loop retries at least once even when timeout is 0 / interval is 0
  done

  if [[ -x "$scripts_dir/session_restore.sh" ]]; then
    if ! "$scripts_dir/session_restore.sh"; then
      log_error "Session restore failed"
    fi
  else
    log_warn "Session restore helper not found or not executable: $scripts_dir/session_restore.sh"
  fi

  if [[ ! -x "$scripts_dir/session_capture.sh" ]]; then
    log_error "Session capture helper not found or not executable: $scripts_dir/session_capture.sh"
    return 1
  fi
  exec "$scripts_dir/session_capture.sh"
}

if [[ "${BASH_SOURCE[0]}" == "${0:-}" ]]; then
  main "$@"
fi
