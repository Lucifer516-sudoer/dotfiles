#!/usr/bin/env bash
# scripts/common.sh
#
# Shared helpers sourced by scripts/pre-boot.sh and scripts/bootstrap.sh.
# Defines functions only — does not execute anything on source so it is safe
# to import in test runners and consuming scripts alike.
#
# Provides:
#   require_root, require_user, log_phase, log_info, log_warn, log_error, die,
#   load_env, pkg_installed, svc_enabled, stow_category, file_differ

# Resolve the scripts/ directory and the repo root from this file's location.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# --- logging -----------------------------------------------------------------

# Print a timestamped, single-line log message to stdout.
#   [HH:MM:SS] [LEVEL] message
log_line() {
  local level="$1"; shift
  printf '[%s] [%s] %s\n' "$(date +%H:%M:%S)" "$level" "$*"
}

log_phase() { log_line "PHASE" "$*"; }
log_info()  { log_line "INFO"  "$*"; }
log_warn()  { log_line "WARN"  "$*"; }
log_error() { log_line "ERROR" "$*"; }

# Log an error message to stderr and return 1.
#
# Consuming scripts (pre-boot.sh, bootstrap.sh) run with `set -euo pipefail`,
# so a non-zero return from `die` is fatal there — it exits the script. Using
# `return` (not `exit`) keeps `die` testable: a test can call it, capture the
# non-zero rc, and keep asserting.
die() {
  log_error "$*" >&2
  return 1
}

# --- gating ------------------------------------------------------------------

require_root() {
  if [[ $EUID -ne 0 ]]; then
    die "must run as root"
  fi
}

require_user() {
  if [[ $EUID -eq 0 ]]; then
    die "must run as user"
  fi
}

# --- secrets -----------------------------------------------------------------

# Source scripts/.env if present (exporting every variable), warn and continue
# if missing. Silent on success so callers can capture stdout without pollution.
load_env() {
  local env_file="$SCRIPT_DIR/.env"
  if [[ ! -f "$env_file" ]]; then
    log_warn "load_env: $env_file not found — secret-dependent steps skipped"
    return 0
  fi
  set -a
  # shellcheck disable=SC1090
  source "$env_file"
  set +a
}

# --- package / service helpers -----------------------------------------------

pkg_installed() {
  pacman -Qq "$1" >/dev/null 2>&1
}

svc_enabled() {
  systemctl is-enabled "$1" >/dev/null 2>&1 || return 1
}

# --- stow --------------------------------------------------------------------

# Stow a single category directory (from REPO_ROOT) targeting $HOME.
#   - missing category dir  -> warn + return 0 (skip)
#   - stow not installed    -> warn + return 0 (skip)
#   - dry-run conflict      -> warn + return 0 (skip)
#   - otherwise             -> stow --restow (idempotent re-run safe)
stow_category() {
  local cat="$1"
  local target_dir="$REPO_ROOT/$cat"

  if [[ ! -d "$target_dir" ]]; then
    log_warn "stow_category: warn — category '$cat' not found at $target_dir, skipping"
    return 0
  fi

  if ! command -v stow >/dev/null 2>&1; then
    log_warn "stow_category: stow not installed, skipping '$cat'"
    return 0
  fi

  # Detect conflicts without touching anything.
  if ! stow -n --target="$HOME" --dir="$REPO_ROOT" "$cat" >/dev/null 2>&1; then
    log_warn "stow_category: conflicts detected for '$cat', skipping"
    return 0
  fi

  stow --restow --target="$HOME" --dir="$REPO_ROOT" "$cat"
}

# --- file comparison ---------------------------------------------------------

# Return 0 if the two files differ, 1 if they are identical (inverted cmp).
file_differ() {
  if cmp -s "$1" "$2"; then
    return 1
  else
    return 0
  fi
}
