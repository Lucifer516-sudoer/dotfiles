# Agent Guidelines — Dotfiles Rice

## Hyprland Configuration Rules

- **Reference Policy:** Treat external dotfiles (such as Omarchy in `reference/omarchy/`)
  strictly as visual/structural inspiration — never copy config keys or section paths
  verbatim from them into Hyprland configs.

- **Schema Verification Before Writing:** Before adding or modifying any key in
  `hypr/.config/hypr/hyprland.lua` or any `hypr/.config/hypr/**/*.lua`, verify the
  exact section and option name against the locally installed Hyprland binary:

  ```bash
  hyprctl descriptions | grep -i "<key_or_section>"
  ```

  Only use keys that appear in `hyprctl descriptions` output. Invalid keys will be
  silently ignored or cause Hyprland to fail to load.

- **Commit Hyprland changes as their own concern** — do not bundle with unrelated
  modifications (e.g. btop, waybar, starship).
