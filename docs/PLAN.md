# Plan: Rice tmux session

Status: complete (committed as `3cf3d32`, tmux-only concern).

1. ✅ Create `tmux/.config/tmux/tmux.conf` — base config with Nord riced styles + core settings + new bindings (M-x session chooser, M-R reload). Prefix set to `C-b` (was `None`, which made tmux unusable).
2. ✅ Update `terminal.conf` — source tmux.conf, keep a clean status bar override.
3. ✅ Update `tor.conf` — source tmux.conf, keep tor bindings + tor status override.
4. ✅ Update `workspace.conf` — source tmux.conf, keep program bindings, remove duplicated style block (~60 lines removed).
5. ✅ Verify: parse-check each conf with `tmux -f <conf> start-server` + `show-options -g`; attach smoke test if a display is available.
6. ✅ Commit tmux changes only (unrelated fuzzel/ghostty/hypr/theme-gen edits left unstaged).
