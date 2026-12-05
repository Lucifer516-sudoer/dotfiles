# Decisions: Dotfiles Bootstrap System

**Source:** `docs/SPEC.md` (approved) + architect design document

| Decision | Alternative considered | Why rejected |
|----------|----------------------|--------------|
| Stow each category from repo root targeting `$HOME` | Stow from within `.config/` subdirs | Inconsistent across categories (`zshrc` has top-level `.zshrc`); root-target is uniform |
| `--restow` for re-runs | `--adopt` every run | `--adopt` could silently clobber user edits; `--restow` is safe and idempotent |
| Per-phase idempotency guards (no sentinel file) | Sentinel marker file `/var/lib/dotfiles/pre-boot.done` | Sentinel blocks legitimate partial re-runs after fixing a failure |
| Human-readable line logs, stdout only by default | JSON log to file | Single-user script; JSON adds complexity for no operational gain |
| `common.sh` sourced by both scripts | Duplicate inline functions | Duplication violates DRY; `common.sh` is the natural seam |
| `.env.example` committed, `.env` ignored | Neither committed | `.env.example` documents expected keys; `.env` must never be committed |
| Bash, no new config tool | chezmoi / ansible | Spec explicitly forbids; single user, Bash is sufficient |
| `pre-boot.sh` root-run; `bootstrap.sh` user-run | Single script run as root | Dotfile stow must run as the user; separating concerns is cleaner |
| `set -euo pipefail` in both scripts | `set -e` only | `pipefail` catches silent pipeline failures; `u` catches unset vars |

## Script layout (final)
```
scripts/
├── pre-boot.sh          # root-run: packages, services, base config
├── bootstrap.sh         # user-run: stow dotfiles + riced configs
├── common.sh            # shared helpers (sourced by both scripts)
├── .env.example         # secret template (committed, gitignored .env)
├── .env                 # user secrets (gitignored, never committed)
└── lib/.gitkeep         # reserved for future helpers (YAGNI for now)
```

## Stow category order (deterministic)
1. zshrc, 2. starship, 3. tmux, 4. kitty/alacritty/ghostty, 5. hypr, 6. waybar,
7. fuzzel/rofi, 8. btop/neofetch, 9. nvim/lazygit/ranger, 10. gtk/mime,
11. vscode, 12. matugen

## .gitignore additions
- `scripts/.env` (never commit real secrets)

## tmux subset
`tmux` category is stowed by bootstrap; tmux parse-check runs in bootstrap verify phase. tpm plugins are not installed (spec non-goal); tmux.conf guards plugin lines with `|| true`.

### tmux prefix decision
| Decision | Alternative considered | Why rejected |
|----------|----------------------|--------------|
| Prefix `C-b` (tmux default) | `None` (no prefix) | `None` removed all prefix-bound tmux commands, making tmux effectively unusable; `C-b` restores usability while keeping all `M-` shortcuts |

---

# Decisions: Waybar palette & bar surface

**Problem:** the bar rendered see-through regardless of theme. GTK CSS resolves an
undefined `@color` reference to **transparent** and silently drops the whole
declaration (verified with `Gtk.CssProvider` + `get_property`: `background:
alpha(@module_bg, 0.94)` → `Gdk.RGBA(0,0,0,0)`). `style.css` referenced 9 Material
role names (`module_bg`, `module_fg`, `outline`, `primary`, `primary_container`,
`on_primary_container`, `secondary`, `tertiary`, `error`) that the generated
palette did not define, so the bar background, borders, launcher pill and the
active-workspace pill all vanished.

| Decision | Alternative considered | Why rejected |
|----------|----------------------|--------------|
| One palette *contract*: the generated `theme/waybar/colors.css` must define every `@name` `style.css` uses | Keep two vocabularies (generic ANSI names vs Material roles) | The mismatch was the bug; it silently re-breaks on every re-theme |
| Both writers (`scripts/matugen-apply.sh`, `scripts/theme-gen`) emit the same full role list | Single writer | `theme-gen` (static Nord) and `matugen-apply.sh` (wallpaper-derived) are both legitimate entry points; both must produce the same contract |
| `scripts/check-waybar-palette` fails the build when a referenced name is undefined | Rely on visual inspection | The failure mode is invisible in logs — GTK emits no warning — so only an explicit check catches it |
| matugen's `config.toml` template writes to `~/.local/state/dotfiles/theme/waybar/colors.css` | Keep writing `~/.config/waybar/colors.css` | `~/.config/waybar` is a symlink into the repo, so matugen was clobbering a tracked file with a third name set; the state dir is the generated-output location style.css imports |
| `waybar/.config/waybar/colors.css` kept as a one-line `@import` shim | Delete it | Nothing imports it today, but it documents where the palette lives and survives a re-stow |
| Bar surface is translucent (`alpha(@background, 0.45)`, pills `alpha(@module_bg, 0.72)`) + Hyprland `layerrule blur` | Opaque solid strip | User chose frosted glass; without the layer rule translucency just shows an unblurred wallpaper and reads as washed-out |
| `hl.layer_rule{ name, match = { namespace = "^waybar$" }, blur, ignore_alpha = 0.2 }` with `ignore_alpha` | `blur` alone | `ignore_alpha` keeps the fully transparent gaps between the left/centre/right pills unblurred, so only real surfaces get glass |

## Verified
- `namespace: waybar` confirmed via `hyprctl layers`; `hl.layer_rule` fields verified
  against `/usr/share/hypr/stubs/hl.meta.lua` (`HL.LayerRuleSpec`).
- `scripts/check-waybar-palette` fails on the old palette (9 missing names) and passes
  on the regenerated one; `hyprctl reload` reports no config errors.

---

# Decisions: QML intellisense for QuickShell

| Decision | Alternative considered | Why rejected |
|----------|----------------------|--------------|
| `darealshinji.qml-vscode` on VS Code OSS | Other QML extensions | Best maintained QML Language Server extension; reads shipped `.qmltypes` |
| Absolute path `/usr/lib/qt6/qml/Quickshell` | Env var `$QUICKSHELL_QML_DIR` | Confirmed on this workstation; spec allows absolute path; simpler |
| `extensions.txt` + `settings.json` committed | CLI install script | `extensions.txt` is existing source of truth; install manually (spec non-goal) |
| Configure at category level (`vscode/.config/vscode/settings.json`) | Per-workspace `.vscode/settings.json` | Single-user dotfiles; category config applies everywhere |
| `kiroAgent.configureMCP` out of scope | Merge/replace settings.json | That key lives in `./.vscode/settings.json` (repo workspace settings), not in the stowed `vscode/.config/vscode/settings.json` being modified; nothing to preserve in this file |

## Verification checklist
- [ ] `darealshinji.qml-vscode` appended to `vscode/extensions.txt`
- [ ] `qml.qmlImportPaths` and `qml.qmlTypesPaths` set in `settings.json`
- [ ] `kiroAgent.configureMCP` preserved
- [ ] Extension installed manually; `shell.qml` opens with Quickshell completions + hover
