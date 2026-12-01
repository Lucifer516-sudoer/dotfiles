# Plan: Rice tmux session

1. Create `tmux/.config/tmux/tmux.conf` — base config with Nord riced styles + core settings + new bindings (M-x session chooser, M-R reload).
2. Update `terminal.conf` — source tmux.conf, keep a clean status bar override.
3. Update `tor.conf` — source tmux.conf, keep tor bindings + tor status override.
4. Update `workspace.conf` — source tmux.conf, keep program bindings, remove duplicated style block.
5. Verify: parse-check each conf with `tmux -f <conf> start-server` + `show-options -g`; attach smoke test if a display is available.
6. Commit tmux changes only.
