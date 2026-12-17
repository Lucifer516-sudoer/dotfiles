#!/usr/bin/env bash
set -euo pipefail
set -x # debug mode to show out what we are doing

# Resolve the dotfiles root directory regardless of where the script is run from
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$SCRIPT_DIR/../packages"

mkdir -p "$PKG_DIR"

set -x # Show executed commands
pacman -Qenq | tee "$PKG_DIR/pacman.txt"
pacman -Qemq | tee "$PKG_DIR/aur.txt"