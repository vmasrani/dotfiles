#!/bin/zsh
# shellcheck shell=zsh
# shellcheck source=install/install_functions.sh
# ===================================================================
# Dotfiles Setup Script
# ===================================================================
# Installs and configures all dotfiles and required tools
# Usage: ./setup.sh
# ===================================================================

set -e
cd "$(dirname "$0")"

# Source the installation functions
source "./install/install_functions.sh"
source "./shell/gum_utils.sh"
source "./install/install_iterm2_prefs.sh"

# Unattended run: no Homebrew prompts or hints, no git credential prompts.
export NONINTERACTIVE=1 HOMEBREW_NO_ENV_HINTS=1 GIT_TERMINAL_PROMPT=0

# Ask for the sudo password ONCE and keep the ticket alive for the whole run so
# later sudo / brew cask / chsh calls never re-prompt.
sudo -v
(while true; do sudo -n true; sleep 50; kill -0 "$$" || exit; done 2>/dev/null) &
SUDO_KEEPALIVE_PID=$!
trap 'kill "$SUDO_KEEPALIVE_PID" 2>/dev/null' EXIT

# Prepend user bin dirs (whether or not they exist yet) so a re-run finds tools
# installed on a previous pass instead of rebuilding them.
bootstrap_path

# auto-answer dpkg/apt prompts during unattended Linux bootstraps
[[ "$OS_TYPE" != "mac" ]] && export DEBIAN_FRONTEND=noninteractive
# sudo's env_reset strips DEBIAN_FRONTEND from every later apt call, so persist
# the choice in debconf itself, which survives the reset
[[ "$OS_TYPE" != "mac" ]] && echo 'debconf debconf/frontend select Noninteractive' | sudo debconf-set-selections

# Register every third-party apt repo once and run a single apt-get update
# (no-op on macOS).
ensure_apt_repos

# install zsh (homebrew is macOS-only)
if [[ "$OS_TYPE" == "mac" ]]; then
    install_if_missing brew install_homebrew
fi
install_if_missing zsh install_zsh

# install dotfiles
install_if_dir_missing ~/dotfiles/local install_local_dotfiles

# generate plugin configs from templates
# generate_plugin_configs

install_dotfiles
install_if_missing gum install_gum # Terminal UI styling (Charm)
install_meslo_font # MesloLGS Nerd Font Mono
install_p10k_fonts # MesloLGS NF fonts for Powerlevel10k theme and iTerm2 profiles
install_iterm2 # iTerm2 terminal emulator (macOS only)
install_ghostty # Ghostty terminal emulator (macOS only)


# install essentials
install_if_dir_missing ~/.zprezto install_zprezto                                # Zsh framework for configuration with themes and plugins
install_if_dir_missing ~/.zprezto/contrib/fzf-tab-completion install_fzf_tab_completion  # Tab completion with fuzzy search for Zsh
install_if_dir_missing ~/.tmux/plugins/tpm install_tpm                           # Tmux Plugin Manager for extending tmux functionality
install_modern_bash                                                               # bash 5+ required by tmux-powerkit theme (fails loudly if missing)
install_if_dir_missing ~/bin/_git-fuzzy install_git_fuzzy                        # Fuzzy finder for git commands and operations
install_if_dir_missing ~/bin/_diff-so-fancy install_diff_so_fancy                # Git diff output formatter with improved readability

# install binaries
install_if_missing unzip install_unzip # Unzip utility required for various installations
install_if_missing bun install_bun # Bun JavaScript runtime and package manager
install_nvm # Node Version Manager with LTS Node.js (idempotent + resumable; keyed on nvm's own node)
install_if_missing npm install_npm # Node.js package manager
install_if_missing yarn install_yarn # Yarn package manager
install_if_missing pm2 install_pm2 # Process manager for Node.js applications
install_if_missing go install_go # Go programming language and toolchain
install_if_missing bfs install_bfs # Breadth-first search for filesystem traversal
install_if_missing eza install_eza # Modern replacement for ls with color and git integration
install_if_missing fzf install_fzf # Command-line fuzzy finder for files, history, and more
install_if_missing cargo install_cargo # Rust package manager and build system
install_if_missing sccache install_sccache # Shared compilation cache wired into ~/.cargo/config.toml
install_if_missing uv install_uv # Python package manager (must be before uvx_tools)
install_if_missing tldr install_tealdeer # Simplified and community-driven man pages
install_if_missing hx install_helix # Modern terminal-based text editor
install_if_missing glow install_glow # Markdown terminal viewer
install_if_missing mdterm install_mdterm # Markdown terminal viewer with style (fzf-preview, g alias)
install_if_missing lazygit install_lazygit # Terminal UI for git commands
install_if_missing lazydocker install_lazydocker # Terminal UI for managing Docker containers
install_if_missing lazysql install_lazysql # Terminal UI for database management
install_if_missing btop install_btop # Resource monitor with CPU, memory, disk, network stats
install_if_missing ctop install_ctop # Container metrics and monitoring
install_if_missing htop install_htop # Interactive process viewer (Homebrew on macOS, apt on Linux)
install_if_missing bat install_bat # Syntax highlighting cat replacement
install_tmux # Terminal multiplexer; upgrades to latest source build (image support) when below 3.9
install_if_missing et install_et # Eternal Terminal: roaming SSH that passes tmux images through (use `ett <host>`)

# Install tmux plugins now that tmux is available (loud + verified; see fn)
install_tmux_plugins
install_if_missing rg install_rg # Fast recursive grep alternative
install_if_missing fd install_fd # Fast find alternative
install_if_missing jq install_jq # Command-line JSON processor
install_if_missing pq install_pq # Command-line protobuf processor
install_if_missing yq install_yq # Command-line yaml processor
install_if_missing csvcut install_csvcut # CSV column extractor from csvkit
install_if_missing duckdb install_duckdb # SQL engine for CSV/Parquet/JSON; powers table previews
install_if_missing claude install_claude_code_cli # Claude code CLI
install_if_missing chafa install_chafa # ASCII art image renderer
install_if_missing "${OS_CLIPBOARD:-xclip}" install_xclip # Clipboard for tmux (xclip on Linux, pbcopy on macOS)
install_if_missing "${OS_CLIPBOARD:-xsel}" install_xsel   # Clipboard for tmux (xsel on Linux, pbcopy on macOS)
install_if_missing uwu-cli install_uwu # uwu-cli for terminal UI
ensure_codex # OpenAI Codex CLI; repairs wrappers whose platform binary is missing
install_if_missing opencode install_opencode # OpenCode AI coding TUI

# install tools that depend on uv (must be after uv installation)
install_if_missing rich install_rich_cli # Rich CLI for terminal output
install_if_missing markitdown install_markitdown # Markdown converter via uv
install_if_missing vd install_visidata # Terminal data viewer via uv
install_if_missing ty install_ty # Ty CLI tool via uv

# install language servers (must be after npm and cargo installation)
install_if_missing shellcheck install_shellcheck # Shell script linter
install_if_missing bats install_bats # Shell test framework (tools/tests/*.bats)
install_if_missing ruff install_ruff # Python linter and formatter (Astral)
install_if_missing sourcery install_sourcery # AI-powered Python code reviewer
install_if_missing biome install_biome # JS/TS linter and formatter
install_if_missing shfmt install_shfmt # Shell script formatter
install_if_missing yamllint install_yamllint # YAML linter
install_if_missing hadolint install_hadolint # Dockerfile linter
install_if_missing golangci-lint install_golangci_lint # Go linter
install_if_missing just install_just # Just command runner (justfiles)
install_if_missing gh install_gh # GitHub CLI
install_if_missing bash-language-server install_bash_language_server # Bash LSP for editor integration
install_if_missing yaml-language-server install_yaml_language_server # YAML LSP for editor integration
install_if_missing vscode-html-language-server install_vscode_langservers_extracted # HTML/CSS/JSON/ESLint language servers
install_if_missing markdown-oxide install_markdown_oxide # Markdown LSP for Helix
install_if_missing simple-completion-language-server install_simple_completion_language_server # Simple completion LSP
install_if_missing taplo install_taplo_cli # TOML LSP and formatter

# build only our custom helix grammars (stock ones ship with the package)
install_helix_grammars

if [[ "$OS_TYPE" == "mac" ]]; then
    gum_info "If you haven't already, configure these macOS keyboard settings:"
    gum_info "  1. System Settings → Keyboard → Remap Caps Lock to Control"
    gum_info "  2. System Settings → Keyboard → Key repeat rate → Fast"
    gum_info "  3. System Settings → Keyboard → Delay until repeat → Short"
fi

# Last: fails loud if iTerm2 is running, after everything else has finished
install_iterm2_prefs

gum_box_success "Setup completed successfully. All necessary tools and configurations have been installed and set up."
