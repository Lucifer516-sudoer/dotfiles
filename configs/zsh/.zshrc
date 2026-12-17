# --- 1. Environment & Paths ---
# Consolidate all PATH modifications in one place.
# Note: Put user-specific paths before $PATH so they take precedence.
export PATH="$HOME/bin:$HOME/.local/bin:$HOME/.opencode/bin:/usr/local/bin:$PATH:$HOME/.turso"

# Load custom environment variables if the file exists
[[ -f "$HOME/.zshenv" ]] && source "$HOME/.zshenv"

# --- 2. Oh My Zsh ---
export ZSH="$HOME/.oh-my-zsh"

# Disable OMZ theme since Starship handles the prompt
ZSH_THEME=""

zstyle ':omz:update' mode reminder
zstyle ':omz:update' frequency 14

plugins=(
    git
    python
    zsh-navigation-tools
)

# Add custom completion functions BEFORE OMZ runs compinit
fpath+=~/.zfunc

source "$ZSH/oh-my-zsh.sh"

# --- 3. Prompt & Integrations ---
# Starship configuration (must be set before initializing Starship)
export STARSHIP_CONFIG="$HOME/.local/state/dotfiles/theme/starship.toml"
eval "$(starship init zsh)"

# Shell completions
command -v ty &>/dev/null && eval "$(ty generate-shell-completion zsh)"

# Kiro shell integration
[[ "$TERM_PROGRAM" == "kiro" ]] && source "$(kiro --locate-shell-integration-path zsh)"
