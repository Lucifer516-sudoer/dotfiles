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
