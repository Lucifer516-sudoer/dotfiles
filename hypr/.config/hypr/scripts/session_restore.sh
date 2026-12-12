#!/usr/bin/env bash
# Restore recognized clients from an eligible Hyprland session snapshot.
set -uo pipefail

SNAPSHOT_VERSION=1
SNAPSHOT_JSON=""
MATCHED_CLIENT_JSON=""
USED_ADDRESSES=""
DESKTOP_CLASSES=()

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

snapshot_path() {
  local state_home="${XDG_STATE_HOME:-${HOME:-}/.local/state}"
  printf '%s\n' "$state_home/hyprland-session/snapshot.json"
}

desktop_directories() {
  local data_home="${XDG_DATA_HOME:-${HOME:-}/.local/share}"
  local data_dirs="${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
  printf '%s\n' "$data_home/applications"
  local -a data_dir_list=()
  IFS=: read -ra data_dir_list <<<"$data_dirs"
  local dir
  for dir in "${data_dir_list[@]}"; do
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

_private_directory() {
  local path="$1"
  if [[ -L "$path" ]]; then
    log_error "unsafe snapshot directory: $path"
    return 1
  fi
  (umask 077; mkdir -p "$path") || return 1
  [[ -L "$path" ]] && return 1
  [[ -d "$path" ]] || return 1
  local owner
  owner=$(stat -c %u "$path" 2>/dev/null) || return 1
  [[ "$owner" == "$(id -u)" ]] || return 1
  chmod 700 "$path"
}

write_snapshot() {
  local payload="$1" path="$2"
  if ! jq -e 'type == "object" and .version == 1 and (.eligible | type == "boolean") and (.clients | type == "array")' <<<"$payload" >/dev/null 2>&1; then
    log_error "unsupported snapshot version or schema"
    return 1
  fi
  local dir="${path%/*}"
  [[ "$dir" == "$path" ]] && dir="."
  _private_directory "$dir" || return 1
  local tmp
  tmp=$(mktemp "$dir/.snapshot-XXXXXX") || return 1
  chmod 600 "$tmp" || { rm -f -- "$tmp"; return 1; }
  if ! printf '%s\n' "$payload" >"$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  sync "$tmp" 2>/dev/null || sync 2>/dev/null || true
  if ! mv -f -- "$tmp" "$path"; then
    rm -f -- "$tmp"
    return 1
  fi
  return 0
}

consume_snapshot() {
  local path="$1"
  SNAPSHOT_JSON=""
  [[ -e "$path" || -L "$path" ]] || return 1
  if [[ -L "$path" || ! -f "$path" ]]; then
    log_warn "Discarding unsafe session snapshot at $path"
    rm -f -- "$path"
    return 1
  fi
  local owner
  owner=$(stat -c %u "$path" 2>/dev/null) || return 1
  if [[ "$owner" != "$(id -u)" ]]; then
    log_warn "Discarding unsafe session snapshot at $path"
    rm -f -- "$path"
    return 1
  fi
  local raw
  if ! raw=$(cat -- "$path" 2>/dev/null); then
    log_warn "Discarding invalid session snapshot at $path"
    rm -f -- "$path"
    return 1
  fi
  if ! jq -e 'type == "object"' <<<"$raw" >/dev/null 2>&1; then
    log_warn "Discarding invalid session snapshot at $path"
    rm -f -- "$path"
    return 1
  fi
  if ! jq -e --argjson version "$SNAPSHOT_VERSION" '.version == $version and (.eligible | type == "boolean") and (.clients | type == "array")' <<<"$raw" >/dev/null 2>&1; then
    log_warn "Discarding invalid or ineligible session snapshot at $path"
    local eligible_val
    eligible_val=$(jq -r '.eligible | tostring' <<<"$raw")
    if [[ "$eligible_val" != "true" ]]; then
      return 1
    fi
    rm -f -- "$path"
    return 1
  fi
  if ! jq -e '.eligible == true' <<<"$raw" >/dev/null 2>&1; then
    log_warn "Discarding invalid or ineligible session snapshot at $path"
    return 1
  fi
  if ! jq -e '
      (.clients | all(
        type == "object"
        and (.desktopId | type == "string")
        and (.desktopId | endswith(".desktop"))
        and (.desktopId | test("^[A-Za-z0-9._-]+$"))
        and ((.desktopId | test("^-")) | not)
        and ((.desktopId | test("^[.]")) | not)
        and ((.desktopId | contains("/")) | not)
        and ((.desktopId | contains("\\")) | not)
        and (.floating | type == "boolean")
        and (.fullscreen | type == "boolean")
      ))' <<<"$raw" >/dev/null 2>&1; then
    log_warn "Discarding invalid or ineligible session snapshot at $path"
    rm -f -- "$path"
    return 1
  fi
  # Extended validation of optional fields: skip individually invalid
  # records, drop out-of-range geometry, drop an invalid activeWorkspace.
  # Core fields above remain fail-closed for the whole snapshot.
  local client_count ci rec filtered_clients='[]' rec_desktop
  client_count=$(jq '.clients | length' <<<"$raw")
  for ((ci = 0; ci < client_count; ci++)); do
    rec=$(jq -c ".clients[$ci]" <<<"$raw")
    if ! jq -e '
        def intopt: if type == "number" then . == floor else false end;
        if .workspace != null and (.workspace | type) != "object" then false
        elif .monitor != null and (.monitor | type) != "string" then false
        elif .geometry != null and (.geometry | type) != "object" then false
        else
          (((.workspace.id == null) or (.workspace.id | intopt))
           and ((.workspace.name == null) or (.workspace.name | type == "string"))
           and (((.geometry.x == null) or (.geometry.x | type == "number"))
                and ((.geometry.y == null) or (.geometry.y | type == "number"))
                and ((.geometry.width == null) or (.geometry.width | type == "number"))
                and ((.geometry.height == null) or (.geometry.height | type == "number"))))
        end' <<<"$rec" >/dev/null 2>&1; then
      rec_desktop=$(jq -r '.desktopId // "?"' <<<"$rec")
      log_warn "Skipping invalid session record $ci (desktopId '$rec_desktop')"
      continue
    fi
    if jq -e '
        (.geometry != null) and (
          ((.geometry.x != null) and ((.geometry.x < 0) or (.geometry.x > 2))) or
          ((.geometry.y != null) and ((.geometry.y < 0) or (.geometry.y > 2))) or
          ((.geometry.width != null) and ((.geometry.width < 0) or (.geometry.width > 2))) or
          ((.geometry.height != null) and ((.geometry.height < 0) or (.geometry.height > 2)))
        )' <<<"$rec" >/dev/null 2>&1; then
      rec_desktop=$(jq -r '.desktopId // "?"' <<<"$rec")
      log_warn "Dropping out-of-range geometry for record $ci (desktopId '$rec_desktop')"
      rec=$(jq -c 'del(.geometry)' <<<"$rec")
    fi
    filtered_clients=$(jq -c --argjson cur "$filtered_clients" --argjson rec "$rec" '$cur + [$rec]' <<<"null")
  done
  local active_valid filtered
  active_valid=$(jq -r '
    def intopt: if type == "number" then . == floor else false end;
    if .activeWorkspace == null then "absent"
    elif (.activeWorkspace | type) != "object" then "invalid"
    elif (((.activeWorkspace.id != null) and ((.activeWorkspace.id | intopt) | not))
          or ((.activeWorkspace.name != null) and ((.activeWorkspace.name | type) != "string"))) then "invalid"
    else "valid" end' <<<"$raw")
  if [[ "$active_valid" == "invalid" ]]; then
    log_warn "Dropping invalid activeWorkspace from session snapshot"
  fi
  filtered=$(jq -c --argjson clients "$filtered_clients" --arg active_valid "$active_valid" '.clients = $clients | if $active_valid == "invalid" then .activeWorkspace = null else . end' <<<"$raw") || return 1
  raw="$filtered"

  local consumed
  consumed=$(jq -c '.eligible = false' <<<"$raw") || return 1
  if ! write_snapshot "$consumed" "$path"; then
    log_error "Could not consume session snapshot at $path"
    rm -f -- "$path"
    return 1
  fi
  sync -- "$path" 2>/dev/null || sync 2>/dev/null || true
  SNAPSHOT_JSON="$raw"
  return 0
}

parse_desktop_bool() {
  local value="${1,,}"
  case "$value" in
    1 | yes | true | on) printf '%s\n' true ;;
    "" | 0 | no | false | off) printf '%s\n' false ;;
    *) return 1 ;;
  esac
}

find_desktop_entry() {
  local desktop_id="$1"
  DESKTOP_CLASSES=()
  if [[ "$desktop_id" != *.desktop || "$desktop_id" == */* || "$desktop_id" == *\\* || "$desktop_id" == -* || "$desktop_id" == .* ]] || ! [[ "$desktop_id" =~ ^[A-Za-z0-9._-]+$ ]]; then
    log_warn "Skipping unsupported desktop identity '$desktop_id'"
    return 1
  fi
  local dir path rel candidate matches=() file type_val hidden_val nodisplay_val hidden_bool nodisplay_bool wm_class stem
  while IFS= read -r dir; do
    [[ -d "$dir" ]] || continue
    matches=()
    while IFS= read -r path; do
      [[ -n "$path" ]] || continue
      rel="${path#"$dir"/}"
      candidate="${rel//\//-}"
      [[ "$candidate" == "$desktop_id" ]] && matches+=("$path")
    done < <(find "$dir" -type f -name '*.desktop' 2>/dev/null | sort)
    [[ ${#matches[@]} -eq 0 ]] && continue
    if [[ ${#matches[@]} -ne 1 ]]; then
      log_warn "Skipping ambiguous desktop identity '$desktop_id'"
      return 1
    fi
    file="${matches[0]}"
    type_val=$(desktop_entry_value "$file" Type)
    hidden_val=$(desktop_entry_value "$file" Hidden)
    nodisplay_val=$(desktop_entry_value "$file" NoDisplay)
    if ! hidden_bool=$(parse_desktop_bool "$hidden_val"); then
      log_warn "Skipping invalid desktop entry '$desktop_id'"
      return 1
    fi
    if ! nodisplay_bool=$(parse_desktop_bool "$nodisplay_val"); then
      log_warn "Skipping invalid desktop entry '$desktop_id'"
      return 1
    fi
    if [[ "$type_val" != "Application" || "$hidden_bool" == "true" || "$nodisplay_bool" == "true" ]]; then
      log_warn "Skipping unsupported desktop entry '$desktop_id'"
      return 1
    fi
    stem="${desktop_id%.desktop}"
    DESKTOP_CLASSES=("${stem,,}")
    wm_class=$(desktop_entry_value "$file" StartupWMClass)
    [[ -n "$wm_class" ]] && DESKTOP_CLASSES+=("${wm_class,,}")
    return 0
  done < <(desktop_directories)
  log_warn "Skipping uninstalled desktop identity '$desktop_id'"
  return 1
}

hyprctl_json() {
  timeout 1 hyprctl -j "$1" 2>/dev/null
}

lua_string() {
  local value="${1:-}"
  [[ -n "$value" ]] || return 1
  if [[ "$value" =~ ^[A-Za-z0-9_.:+-]+$ ]]; then
    jq -cn --arg v "$value" '$v'
  else
    return 1
  fi
}

workspace_candidate() {
  jq -r '
    if type != "object" then empty
    elif (.name | type == "string" and . != "") then .name
    elif (.id | type == "number" and . == (.id | floor)) then (.id | tostring)
    else empty end' <<<"$1"
}

dispatch_hl() {
  local expression="$1"
  if ! timeout 1 hyprctl dispatch "$expression" >/dev/null 2>&1; then
    log_error "Could not apply Hyprland session placement"
  fi
}

find_matching_client() {
  local clients_json="$1"
  MATCHED_CLIENT_JSON=""
  [[ ${#DESKTOP_CLASSES[@]} -gt 0 ]] || return 1
  local classes_json used_json result address
  classes_json=$(printf '%s\n' "${DESKTOP_CLASSES[@]}" | jq -R . | jq -s .) || return 1
  used_json=$(printf '%s\n' "$USED_ADDRESSES" | jq -R . | jq -s 'map(select(length > 0))') || return 1
  result=$(jq -c --argjson classes "$classes_json" --argjson used "$used_json" '
    def pick:
      if (.class | type == "string" and . != "") then .class
      elif (.initialClass | type == "string" and . != "") then .initialClass
      else "" end;
    map(
      .address as $addr
      | select(
          ($addr | type == "string")
          and ($addr | test("^0x[0-9a-fA-F]+$"))
          and (($used | index($addr)) == null)
          and ((pick | ascii_downcase) as $c | ($classes | index($c)) != null)
        )
    ) | .[0] // empty' <<<"$clients_json") || return 1
  [[ -n "$result" ]] || return 1
  address=$(jq -r '.address' <<<"$result")
  if [[ -n "$USED_ADDRESSES" ]]; then
    USED_ADDRESSES="${USED_ADDRESSES}"$'\n'"${address}"
  else
    USED_ADDRESSES="$address"
  fi
  MATCHED_CLIENT_JSON="$result"
  return 0
}

restore_client() {
  local record="$1" client="$2" monitor="${3:-null}"
  [[ -n "$monitor" ]] || monitor="null"
  local address window workspace_obj workspace_value="" monitor_value="" monitor_name=""
  address=$(jq -r '.address // ""' <<<"$client")
  if ! [[ "$address" =~ ^0x[0-9a-fA-F]+$ ]]; then
    log_warn "Skipping placement for a window without a valid address"
    return 0
  fi
  window=$(jq -cn --arg v "address:$address" '$v')

  workspace_obj=$(jq -c '.workspace // null' <<<"$record")
  if [[ "$workspace_obj" != "null" ]]; then
    local candidate=""
    candidate=$(workspace_candidate "$workspace_obj" 2>/dev/null || true)
    if ! workspace_value=$(lua_string "$candidate"); then
      log_warn "Skipping workspace placement for invalid workspace '$candidate'"
      workspace_value=""
    fi
  fi

  monitor_name=$(jq -r 'if type == "object" then (.name // "") else "" end' <<<"$monitor")
  if [[ -n "$monitor_name" ]]; then
    monitor_value=$(lua_string "$monitor_name" || true)
  fi

  if [[ -n "$workspace_value" ]]; then
    dispatch_hl "hl.dsp.window.move({ window = $window, workspace = $workspace_value, follow = false })"
    if [[ -n "$monitor_value" ]]; then
      dispatch_hl "hl.dsp.workspace.move({ workspace = $workspace_value, monitor = $monitor_value })"
    fi
  fi

  local saved_floating current_floating saved_fullscreen current_fullscreen
  saved_floating=$(jq -r '.floating' <<<"$record")
  current_floating=$(jq -r '(.floating // false) | if . == null or . == false or . == 0 or . == "" then "false" else "true" end' <<<"$client")
  if [[ "$saved_floating" == "true" || "$saved_floating" == "false" ]] && [[ "$saved_floating" != "$current_floating" ]]; then
    if [[ "$saved_floating" == "true" ]]; then
      dispatch_hl "hl.dsp.window.float({ window = $window, action = \"enable\" })"
    else
      dispatch_hl "hl.dsp.window.float({ window = $window, action = \"disable\" })"
    fi
  fi

  saved_fullscreen=$(jq -r '.fullscreen' <<<"$record")
  current_fullscreen=$(jq -r '(.fullscreen // false) | if . == true or . == 1 then "true" else "false" end' <<<"$client")
  if [[ "$saved_fullscreen" == "true" || "$saved_fullscreen" == "false" ]] && [[ "$saved_fullscreen" != "$current_fullscreen" ]]; then
    if [[ "$saved_fullscreen" == "true" ]]; then
      dispatch_hl "hl.dsp.window.fullscreen({ window = $window, action = \"set\", mode = \"fullscreen\" })"
    else
      dispatch_hl "hl.dsp.window.fullscreen({ window = $window, action = \"unset\", mode = \"fullscreen\" })"
    fi
  fi

  if [[ "$saved_floating" == "true" ]] && jq -e '.geometry | type == "object"' <<<"$record" >/dev/null 2>&1; then
    if ! jq -e '
        (.geometry.x | type == "number") and (.geometry.y | type == "number")
        and (.geometry.width | type == "number") and (.geometry.height | type == "number")
        and (.geometry.x >= 0 and .geometry.x <= 2) and (.geometry.y >= 0 and .geometry.y <= 2)
        and (.geometry.width >= 0 and .geometry.width <= 2) and (.geometry.height >= 0 and .geometry.height <= 2)
        ' <<<"$record" >/dev/null 2>&1; then
      log_warn "Skipping invalid floating geometry"
    elif [[ "$monitor" != "null" ]]; then
      local dims gx gy gw gh
      if dims=$(jq -r --argjson m "$monitor" '
          [
            (((($m.x // 0) + .geometry.x * $m.width)) | round),
            (((($m.y // 0) + .geometry.y * $m.height)) | round),
            ((.geometry.width * $m.width) | round),
            ((.geometry.height * $m.height) | round)
          ] | @tsv' <<<"$record" 2>/dev/null); then
        read -r gx gy gw gh <<<"$dims"
        if [[ "$gx" =~ ^-?[0-9]+$ && "$gy" =~ ^-?[0-9]+$ && "$gw" =~ ^-?[0-9]+$ && "$gh" =~ ^-?[0-9]+$ ]] && ((gw > 0 && gh > 0)); then
          dispatch_hl "hl.dsp.window.resize({ window = $window, x = $gw, y = $gh })"
          dispatch_hl "hl.dsp.window.move({ window = $window, x = $gx, y = $gy })"
        else
          log_warn "Skipping invalid floating geometry"
        fi
      else
        log_warn "Skipping invalid floating geometry"
      fi
    fi
  fi
  return 0
}

restore_active_workspace() {
  local payload="$1"
  local workspace_obj candidate="" workspace_value=""
  workspace_obj=$(jq -c '.activeWorkspace // null' <<<"$payload")
  [[ "$workspace_obj" == "null" ]] && return 0
  candidate=$(workspace_candidate "$workspace_obj" 2>/dev/null || true)
  if workspace_value=$(lua_string "$candidate"); then
    dispatch_hl "hl.dsp.focus({ workspace = $workspace_value })"
  else
    log_warn "Skipping focus for invalid active workspace '$candidate'"
  fi
  return 0
}

launcher_finished() {
  local pid="${1:-}" state=""
  [[ -n "$pid" ]] || return 1
  if [[ -r "/proc/$pid/status" ]]; then
    state=$(awk '/^State:/{print $2; exit}' "/proc/$pid/status" 2>/dev/null)
    [[ "$state" == "Z" || "$state" == "X" || "$state" == "x" ]] && return 0
    return 1
  fi
  kill -0 "$pid" 2>/dev/null || return 0
  return 1
}

main() {
  local path
  path=$(snapshot_path)
  if ! consume_snapshot "$path"; then
    return 0
  fi
  local payload="$SNAPSHOT_JSON"

  local monitors="" clients=""
  if ! monitors=$(hyprctl_json monitors); then
    log_error "Could not query Hyprland before restoring the session"
    return 0
  fi
  if ! clients=$(hyprctl_json clients); then
    log_error "Could not query Hyprland before restoring the session"
    return 0
  fi
  if ! jq -e 'type == "array"' <<<"$monitors" >/dev/null 2>&1 || ! jq -e 'type == "array"' <<<"$clients" >/dev/null 2>&1; then
    log_error "Could not query Hyprland before restoring the session"
    return 0
  fi

  local fallback_monitor
  fallback_monitor=$(jq -c '([.[] | select(type == "object" and .focused == true)][0] // .[0] // null)' <<<"$monitors")

  local wait_seconds="${SESSION_RESTORE_WAIT_SECONDS:-10}"
  if ! [[ "$wait_seconds" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    log_warn "Invalid SESSION_RESTORE_WAIT_SECONDS '$wait_seconds'; using 10"
    wait_seconds=10
  fi

  USED_ADDRESSES=""
  local count i record desktop_id client_json launch_name launch_pid="" launch_started=0 launch_reaped=0 launch_status=0 elapsed="" deadline now_val remaining sleep_arg
  count=$(jq '.clients | length' <<<"$payload")
  for ((i = 0; i < count; i++)); do
    record=$(jq -c ".clients[$i]" <<<"$payload")
    desktop_id=$(jq -r '.desktopId' <<<"$record")
    if ! find_desktop_entry "$desktop_id"; then
      continue
    fi

    client_json=""
    if find_matching_client "$clients"; then
      client_json="$MATCHED_CLIENT_JSON"
    fi

    if [[ -z "$client_json" ]]; then
      launch_name="${desktop_id%.desktop}"
      gtk-launch "$launch_name" </dev/null >/dev/null &
      launch_pid=$!
      launch_reaped=0
      launch_status=0
      launch_started=$(now_epoch)
      log_info "Launched $desktop_id"
      deadline=$(awk -v now="$launch_started" -v wait="$wait_seconds" 'BEGIN{printf "%.6f", now + wait}')
      while true; do
        if ! clients=$(hyprctl_json clients); then
          log_error "Could not query Hyprland clients during restore"
          break
        fi
        if find_matching_client "$clients"; then
          client_json="$MATCHED_CLIENT_JSON"
          break
        fi
        if [[ $launch_reaped -eq 0 ]] && launcher_finished "$launch_pid"; then
          wait "$launch_pid" 2>/dev/null
          launch_status=$?
          launch_reaped=1
        fi
        now_val=$(now_epoch)
        if [[ $launch_reaped -eq 1 && $launch_status -ne 0 ]]; then
          elapsed=$(awk -v now="$now_val" -v start="$launch_started" 'BEGIN{print now - start}')
          if awk -v e="$elapsed" 'BEGIN{exit !(e >= 1)}'; then
            log_error "gtk-launch for '$desktop_id' exited with status $launch_status"
            break
          fi
        fi
        if awk -v now="$now_val" -v dl="$deadline" 'BEGIN{exit !(now >= dl)}'; then
          log_warn "Timed out waiting for window from '$desktop_id'"
          break
        fi
        remaining=$(awk -v now="$now_val" -v dl="$deadline" 'BEGIN{r = dl - now; print (r < 0.1 ? r : 0.1)}')
        sleep_arg="$remaining"
        sleep "$sleep_arg" 2>/dev/null || sleep 0.1
      done
      # Deliberately do not wait for a still-running launcher: it may stay in the foreground.
    fi

    [[ -n "$client_json" ]] || continue

    local monitor_json="null" record_monitor_name record_monitor_type
    record_monitor_type=$(jq -r '.monitor | type' <<<"$record")
    if [[ "$record_monitor_type" == "string" ]]; then
      record_monitor_name=$(jq -r '.monitor' <<<"$record")
      monitor_json=$(jq -c --arg name "$record_monitor_name" '([.[] | select(type == "object" and .name == $name)][0] // null)' <<<"$monitors")
    fi
    if [[ "$monitor_json" == "null" || -z "$monitor_json" ]]; then
      monitor_json="$fallback_monitor"
    fi
    restore_client "$record" "$client_json" "$monitor_json"
  done

  restore_active_workspace "$payload"
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "${0:-}" ]]; then
  main "$@"
fi
