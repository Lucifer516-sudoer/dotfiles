# Spec: Rice tmux session

## Goal
Make tmux look cohesive and polished ("riced") across all session configs (workspace, terminal, tor), using the established Nord palette already used by alacritty/nvim in this dotfiles repo.

## Users
- lucifer (single-user dotfiles)

## Constraints
- tmux 3.8 (modern; truecolor, undercurl, strftime in status supported)
- JetBrainsMono Nerd Font installed → Nerd Font icons safe to use
- No tpm plugins installed (~/.tmux/plugins missing) → plugin lines must not break startup
- Existing keybindings in workspace.conf / tor.conf must keep working
- No main tmux.conf currently exists (deleted in git); terminal.conf/tor.conf source a missing `~/.config/tmux/tmux.conf`

## Non-goals
- Installing tpm plugins
- Changing terminal emulators or shell
- Multi-user or server concerns

## Palette (Nord, from alacritty/colors.toml + existing tmux dark bg)
- bg: #191C24 (existing tmux dark status bg), surface: #3B4252
- fg: #D8DEE9, muted: #434C5E
- accent: #8FBCBB (nord4), cyan: #88C0D0 (nord5), green: #A3BE8C, yellow: #EBCB8B, red: #BF616A

## Design
- `tmux.conf`: single base config — settings (prefix C-b for usability, vi keys, mouse, base-index 1, escape-time 0, focus-events, truecolor/undercurl overrides) + riced styles (status, windows, panes, messages, copy mode, clock)
- Status bar (top): left = session pill ( #S + window count); centre = window list; right = attached count + time pill (󰥔 %R)
- Current window: bright pill with ; other windows: muted 
- Pane borders: muted inactive / accent active
- Add: `M-x` session chooser (choose-tree -Zs), `M-R` config reload with display message
- `terminal.conf`, `tor.conf`, `workspace.conf`: source `tmux.conf` then add their own bindings/status overrides

## Acceptance criteria
- `tmux -f ~/.config/tmux/tmux.conf start-server` parses without error
- `show-options -g` reflects the new status styles
- Existing bindings still present in workspace.conf/tor.conf
- Committed as its own concern (not bundled with pre-existing unrelated modifications)
