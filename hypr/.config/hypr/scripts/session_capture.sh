#!/usr/bin/env bash
# Capture private Hyprland session snapshots for orderly shutdowns.
set -uo pipefail

SNAPSHOT_VERSION=1
IPC_TIMEOUT_SECONDS=1
SHUTDOWN_SAFETY_MARGIN_SECONDS=0.25
RELEVANT_EVENTS="activewindow activewindowv2 changefloatingmode closewindow createworkspace createworkspacev2 destroyworkspace destroyworkspacev2 focusedmon focusedmonv2 fullscreen movewindow movewindowv2 moveworkspace moveworkspacev2 monitoradded monitoraddedv2 monitorremoved monitorremovedv2 openwindow renameworkspace workspace workspacev2"
INHIBITOR_PID=""
PRODUCER_PID=""
SNAPSHOT_PATH=""

log_msg() {
  local level="$1"
  shift
  printf '%s %s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$*" >&2
}
log_info() { log_msg INFO "$@"; }
log_warn() { log_msg WARN "$@"; }
log_error() { log_msg ERROR "$@"; }

now_epoch() { date +%s.%N; }

epoch_add() {
  awk -v a="$1" -v b="$2" 'BEGIN{printf "%.6f", a + b}'
}

deadline_passed() {
  local deadline="${1:-}"
  [[ -n "$deadline" ]] || return 1
  awk -v now="$(now_epoch)" -v dl="$deadline" 'BEGIN{exit !(now >= dl)}'
}

snapshot_path() {
  local state_home="${XDG_STATE_HOME:-${HOME:-}/.local/state}"
  printf '%s\n' "$state_home/hyprland-session/snapshot.json"
}

_private_directory() {
  local path="$1"
  if [[ -L "$path" ]]; then
    log_error "unsafe snapshot directory: $path"
    return 1
  fi
  mkdir -p "$path" || return 1
  if [[ ! -d "$path" ]]; then
    log_error "unsafe snapshot directory: $path"
    return 1
  fi
  local owner
  owner=$(stat -c %u "$path" 2>/dev/null) || return 1
  if [[ "$owner" != "$(id -u)" ]]; then
    log_error "unsafe snapshot directory: $path"
    return 1
  fi
  chmod 700 "$path"
}

write_snapshot() {
  local payload="$1" path="$2" deadline="${3:-}"
  if ! jq -e 'type == "object" and .version == 1 and (.eligible | type == "boolean") and (.clients | type == "array")' <<<"$payload" >/dev/null 2>&1; then
    log_error "unsupported snapshot version or schema"
    return 1
  fi
  local dir="${path%/*}"
  [[ "$dir" == "$path" ]] && dir="."
  _private_directory "$dir" || return 1
  if deadline_passed "$deadline"; then
    log_error "snapshot deadline exceeded"
    return 1
  fi
  local tmp
  tmp=$(mktemp "$dir/.snapshot-XXXXXX") || return 1
  chmod 600 "$tmp" || { rm -f "$tmp"; return 1; }
  if ! printf '%s\n' "$payload" >"$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  sync "$tmp" 2>/dev/null || sync 2>/dev/null || true
  if deadline_passed "$deadline"; then
    log_error "snapshot deadline exceeded"
    rm -f "$tmp"
    return 1
  fi
  if ! mv -f "$tmp" "$path"; then
    rm -f "$tmp"
    return 1
  fi
  return 0
}

clear_snapshot_eligibility() {
  local path="$1" deadline="${2:-}"
  [[ -e "$path" || -L "$path" ]] || return 0
  local raw
  if ! raw=$(cat "$path" 2>/dev/null); then
    log_warn "Discarding invalid snapshot at $path"
    rm -f "$path"
    return 0
  fi
  if ! jq -e 'type == "object" and .version == 1 and (.eligible | type == "boolean") and (.clients | type == "array")' <<<"$raw" >/dev/null 2>&1; then
    log_warn "Discarding invalid snapshot at $path: unsupported schema"
    rm -f "$path"
    return 0
  fi
  local cleared
  cleared=$(jq -c '.eligible = false' <<<"$raw") || { rm -f "$path"; return 1; }
  if ! write_snapshot "$cleared" "$path" "$deadline"; then
    rm -f "$path"
    return 1
  fi
  return 0
}

desktop_directories() {
  local data_home="${XDG_DATA_HOME:-${HOME:-}/.local/share}"
  local data_dirs="${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
  printf '%s\n' "$data_home/applications"
  local dir
  local IFS=:
  for dir in $data_dirs; do
    [[ -n "$dir" ]] && printf '%s\n' "$dir/applications"
  done
}

desktop_entry_value() {
  local file="$1" key="$2"
  awk -v key="$key" '
    /^[[:space:]]*\[/ {
      section = $0
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", section)
      in_entry = (section == "[Desktop Entry]")
      next
    }
    in_entry {
      eq = index($0, "=")
      if (eq == 0) next
      k = substr($0, 1, eq - 1)
      v = substr($0, eq + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
      if (k == key) {
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
        print v
        exit
      }
    }' "$file" 2>/dev/null
}

resolve_desktop_id() {
  local app_class="${1:-}"
  [[ -n "$app_class" ]] || return 0
  local sought="${app_class,,}"
  local matches=() seen=()
  local dir path rel desktop_id base stem wm_class already s
  while IFS= read -r dir; do
    [[ -d "$dir" ]] || continue
    while IFS= read -r path; do
      [[ -n "$path" ]] || continue
      rel="${path#"$dir"/}"
      desktop_id="${rel//\//-}"
      already=0
      for s in "${seen[@]:-}"; do
        [[ "$s" == "$desktop_id" ]] && { already=1; break; }
      done
      [[ $already -eq 1 ]] && continue
      seen+=("$desktop_id")
      base="${path##*/}"
      stem="${base%.desktop}"
      wm_class=$(desktop_entry_value "$path" StartupWMClass)
      if [[ "${stem,,}" == "$sought" || "${wm_class,,}" == "$sought" ]]; then
        matches+=("$desktop_id")
      fi
    done < <(find "$dir" -type f -name '*.desktop' 2>/dev/null | sort)
  done < <(desktop_directories)
  if [[ ${#matches[@]} -eq 1 ]]; then
    printf '%s\n' "${matches[0]}"
  elif [[ ${#matches[@]} -eq 0 ]]; then
    log_warn "Skipping window with unresolved app identity '$app_class'"
  else
    local IFS=,
    log_warn "Skipping window with ambiguous app identity '$app_class': ${matches[*]}"
  fi
  return 0
}

build_snapshot() {
  local clients_json="$1" monitors_json="$2" active_json="$3"
  local intermediate
  intermediate=$(jq -c --argjson monitors "$monitors_json" '
    def tobool: if . == null or . == false or . == 0 or . == "" then false else true end;
    def wsmeta:
      if type == "object" then
        with_entries(select((.key == "id" or .key == "name") and ((.value | type == "number") or (.value | type == "string"))))
      else null end;
    def pickclass:
      if (.class | type == "string" and . != "") then .class
      elif (.initialClass | type == "string" and . != "") then .initialClass
      elif (.appId | type == "string" and . != "") then .appId
      else "" end;
    def geom($mon):
      if $mon == null then null
      elif ($mon.width | type) != "number" or ($mon.height | type) != "number" or $mon.width <= 0 or $mon.height <= 0 then null
      else {
        x: (((.at[0] - ($mon.x // 0)) / $mon.width)),
        y: (((.at[1] - ($mon.y // 0)) / $mon.height)),
        width: ((.size[0] / $mon.width)),
        height: ((.size[1] / $mon.height))
      } end;
    ($monitors | map({key: ((.id // null) | tostring), value: .}) | from_entries) as $mon_by_id
    | map(
        (.monitor | tostring) as $mk
        | ($mon_by_id[$mk] // {}) as $mon
        | {
            appClass: pickclass,
            workspace: (.workspace | wsmeta),
            monitor: ($mon.name // null),
            floating: ((.floating // false) | tobool),
            fullscreen: ((.fullscreen // false) | tobool)
          }
        + (if ((.floating // false) | tobool) then
             ((try geom($mon) catch null) as $g | if $g == null then {} else {geometry: $g} end)
           else {} end)
      )' <<<"$clients_json") || return 1

  local active_meta
  active_meta=$(jq -c '
    def wsmeta:
      if type == "object" then
        with_entries(select((.key == "id" or .key == "name") and ((.value | type == "number") or (.value | type == "string"))))
      else null end;
    wsmeta' <<<"$active_json") || return 1

  local count i app_class desktop_id
  count=$(jq 'length' <<<"$intermediate") || return 1
  local -A id_by_index=()
  for ((i = 0; i < count; i++)); do
    app_class=$(jq -r ".[$i].appClass" <<<"$intermediate")
    desktop_id=$(resolve_desktop_id "$app_class")
    [[ -n "$desktop_id" ]] && id_by_index[$i]="$desktop_id"
  done

  local ids_json='{}' idx
  if [[ ${#id_by_index[@]} -gt 0 ]]; then
    ids_json=$(
      for idx in "${!id_by_index[@]}"; do
        jq -cn --arg k "$idx" --arg v "${id_by_index[$idx]}" '{($k): $v}'
      done | jq -s 'add // {}'
    )
  fi

  local captured_at
  captured_at=$(date -u '+%Y-%m-%dT%H:%M:%S+00:00')
  jq -c --argjson ids "$ids_json" --argjson active "$active_meta" --argjson version "$SNAPSHOT_VERSION" --arg captured "$captured_at" '
    {
      version: $version,
      eligible: false,
      capturedAt: $captured,
      activeWorkspace: $active,
      clients: (
        to_entries
        | map(select($ids[(.key | tostring)] != null)
              | .value + {desktopId: $ids[(.key | tostring)]}
              | del(.appClass))
      )
    }' <<<"$intermediate"
}

capture_snapshot() {
  local deadline="${1:-}"
  local clients="" monitors="" active="" query out timeout_arg
  for query in clients monitors activeworkspace; do
    timeout_arg="$IPC_TIMEOUT_SECONDS"
    if [[ -n "$deadline" ]]; then
      if deadline_passed "$deadline"; then
        log_error "shutdown snapshot deadline exceeded"
        return 1
      fi
      timeout_arg=$(awk -v dl="$deadline" -v now="$(now_epoch)" 'BEGIN{r = dl - now; if (r <= 0) exit 1; print (r < 1 ? r : 1)}') || {
        log_error "shutdown snapshot deadline exceeded"
        return 1
      }
    fi
    out=$(timeout "$timeout_arg" hyprctl -j "$query" 2>/dev/null) || {
      log_error "hyprctl -j $query failed"
      return 1
    }
    case "$query" in
      clients) clients="$out" ;;
      monitors) monitors="$out" ;;
      activeworkspace) active="$out" ;;
    esac
  done
  build_snapshot "$clients" "$monitors" "$active"
}

parse_logind_signal() {
  local line="$1"
  local re='\.(PrepareForShutdown)[[:space:]]+\((true|false),?\)'
  if [[ "$line" =~ $re ]]; then
    printf '%s\n' "${BASH_REMATCH[2]}"
  fi
  return 0
}

logind_delay_max_usec() {
  local output
  output=$(timeout 1 gdbus call --system --dest org.freedesktop.login1 --object-path /org/freedesktop/login1 --method org.freedesktop.DBus.Properties.Get org.freedesktop.login1.Manager InhibitDelayMaxUSec 2>/dev/null) || return 1
  local re='<uint64[[:space:]]+([0-9]+)>'
  if [[ "$output" =~ $re ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

shutdown_deadline() {
  local delay_usec="$1" now_val="${2:-}"
  [[ -n "$now_val" ]] || now_val=$(now_epoch)
  local deadline
  deadline=$(awk -v now="$now_val" -v usec="$delay_usec" -v margin="$SHUTDOWN_SAFETY_MARGIN_SECONDS" 'BEGIN{printf "%.6f", now + usec / 1000000 - margin}')
  awk -v now="$now_val" -v dl="$deadline" 'BEGIN{exit !(dl > now)}' || return 1
  printf '%s\n' "$deadline"
}

kill_tree() {
  local pid="$1" sig="${2:-TERM}"
  [[ -n "$pid" ]] || return 0
  local entry child line ppid
  for entry in /proc/[0-9]*; do
    [[ -r "$entry/status" ]] || continue
    ppid=""
    while IFS= read -r line; do
      case "$line" in
        PPid:*)
          ppid="${line#PPid:}"
          ppid="${ppid//[[:space:]]/}"
          break
          ;;
      esac
    done <"$entry/status" 2>/dev/null
    if [[ "$ppid" == "$pid" ]]; then
      child="${entry#/proc/}"
      [[ "$child" != "$pid" ]] && kill_tree "$child" "$sig"
    fi
  done
  kill -"$sig" "$pid" 2>/dev/null || true
}

release_delay_inhibitor() {
  [[ -n "${INHIBITOR_PID:-}" ]] || return 0
  local pid="$INHIBITOR_PID"
  INHIBITOR_PID=""
  if kill -0 "$pid" 2>/dev/null; then
    kill_tree "$pid" TERM
    local i=0
    while kill -0 "$pid" 2>/dev/null && [[ $i -lt 10 ]]; do
      sleep 0.05
      i=$((i + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
      kill_tree "$pid" KILL
    fi
  fi
  wait "$pid" 2>/dev/null || true
  return 0
}

start_delay_inhibitor() {
  INHIBITOR_PID=""
  systemd-inhibit --what=shutdown --mode=delay --who="Hyprland session capture" --why="Writing the final session snapshot" sleep infinity >/dev/null 2>&1 &
  local pid=$!
  sleep 0.1
  if ! kill -0 "$pid" 2>/dev/null; then
    log_warn "Could not acquire logind delay inhibitor"
    wait "$pid" 2>/dev/null || true
    return 1
  fi
  INHIBITOR_PID="$pid"
  return 0
}

is_relevant_event() {
  local line="$1"
  local event="${line%%>>*}"
  [[ "$event" == "$line" ]] && return 1
  case " $RELEVANT_EVENTS " in
    *" $event "*) return 0 ;;
    *) return 1 ;;
  esac
}

handle_shutdown_event() {
  local shutting_down="$1" signal_time="${2:-}"
  if [[ "$shutting_down" == "false" ]]; then
    clear_snapshot_eligibility "$SNAPSHOT_PATH" || log_error "Could not clear cancelled-shutdown eligibility"
    release_delay_inhibitor
    start_delay_inhibitor || true
    return 0
  fi
  if [[ -z "${INHIBITOR_PID:-}" ]]; then
    clear_snapshot_eligibility "$SNAPSHOT_PATH" || log_error "Could not clear stale snapshot eligibility"
    log_warn "No logind delay inhibitor; skipping clean-shutdown snapshot"
    return 0
  fi
  [[ -n "$signal_time" ]] || signal_time=$(now_epoch)
  local marker_cleared=0 success=0 deadline="" delay=""
  if delay=$(logind_delay_max_usec) && deadline=$(shutdown_deadline "$delay" "$signal_time"); then
    clear_snapshot_eligibility "$SNAPSHOT_PATH" "$deadline" || log_error "Could not clear stale snapshot eligibility"
    marker_cleared=1
    local payload="" eligible_payload=""
    if payload=$(capture_snapshot "$deadline"); then
      if eligible_payload=$(jq -c '.eligible = true' <<<"$payload") && write_snapshot "$eligible_payload" "$SNAPSHOT_PATH" "$deadline"; then
        success=1
      fi
    fi
  fi
  if [[ $success -eq 1 ]]; then
    log_info "Saved eligible snapshot for orderly shutdown"
  else
    log_error "Could not save an eligible shutdown snapshot"
    if [[ $marker_cleared -eq 0 ]]; then
      clear_snapshot_eligibility "$SNAPSHOT_PATH" || log_error "Could not clear failed-shutdown eligibility"
    fi
  fi
  release_delay_inhibitor
  start_delay_inhibitor || true
  return 0
}

stop_producers() {
  if [[ -n "${PRODUCER_PID:-}" ]]; then
    local pid="$PRODUCER_PID"
    PRODUCER_PID=""
    kill_tree "$pid" TERM
    wait "$pid" 2>/dev/null || true
  fi
}

cleanup_on_signal() {
  trap - TERM INT
  release_delay_inhibitor
  stop_producers
  exit 0
}

main() {
  local signature="${HYPRLAND_INSTANCE_SIGNATURE:-}" runtime_dir="${XDG_RUNTIME_DIR:-}"
  if [[ -z "$signature" || -z "$runtime_dir" ]]; then
    log_error "Hyprland runtime environment is unavailable"
    return 1
  fi
  SNAPSHOT_PATH=$(snapshot_path)
  clear_snapshot_eligibility "$SNAPSHOT_PATH" || log_error "Could not clear stale snapshot eligibility at startup"

  local debounce="${SESSION_DEBOUNCE_SECONDS:-0.5}"
  if ! [[ "$debounce" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    log_warn "Invalid SESSION_DEBOUNCE_SECONDS '$debounce'; using 0.5"
    debounce=0.5
  fi

  trap cleanup_on_signal TERM INT
  exec 3< <(nc -U "$runtime_dir/hypr/$signature/.socket2.sock" & gdbus monitor --system --dest org.freedesktop.login1 --object-path /org/freedesktop/login1 2>/dev/null & wait)
  PRODUCER_PID=$!

  start_delay_inhibitor || true

  local dirty=0 shutdown_pending=0 session_touched=0 deadline="" line="" rc=0
  local parsed="" signal_time="" payload=""
  while true; do
    IFS= read -r -t "$debounce" -u 3 line
    rc=$?
    if [[ $rc -eq 0 ]]; then
      parsed=$(parse_logind_signal "$line")
      if [[ -n "$parsed" ]]; then
        signal_time=$(now_epoch)
        if [[ "$parsed" == "true" ]]; then
          shutdown_pending=1
          dirty=0
          deadline=""
        else
          shutdown_pending=0
        fi
        handle_shutdown_event "$parsed" "$signal_time"
        continue
      fi
      if [[ $shutdown_pending -eq 0 ]] && is_relevant_event "$line"; then
        dirty=1
        deadline=$(epoch_add "$(now_epoch)" "$debounce")
      fi
      continue
    fi
    if ((rc > 128)); then
      if [[ $dirty -eq 1 && -n "$deadline" ]] && deadline_passed "$deadline"; then
        dirty=0
        deadline=""
        if [[ $session_touched -eq 0 ]]; then
          clear_snapshot_eligibility "$SNAPSHOT_PATH" || log_error "Could not clear stale snapshot eligibility"
          session_touched=1
        fi
        if payload=$(capture_snapshot); then
          write_snapshot "$payload" "$SNAPSHOT_PATH" || log_error "Could not write a Hyprland session snapshot"
        else
          log_error "Could not write a Hyprland session snapshot"
        fi
      fi
      continue
    fi
    log_warn "Hyprland/logind event stream closed"
    break
  done

  release_delay_inhibitor
  stop_producers
  exec 3<&- || true
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "${0:-}" ]]; then
  main "$@"
fi
