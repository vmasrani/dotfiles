#!/bin/bash
# shellcheck shell=bash

source "$HOME/dotfiles/shell/helper_functions.sh"
source "$HOME/dotfiles/shell/gum_utils.sh"

# Detect operating system
if [[ "$OSTYPE" == "darwin"* ]]; then
	OS_TYPE="mac"
	OS_CLIPBOARD="pbcopy"
elif [[ "$OSTYPE" == "linux-gnu"* ]]; then
	OS_TYPE="linux"
else
	gum_error "Unsupported operating system: $OSTYPE"
	exit 1
fi

# apt under sudo loses DEBIAN_FRONTEND (env_reset); pass it explicitly so no
# package can open a debconf dialog during an unattended bootstrap.
apt_install() {
	sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
}

# Vendor "curl | bash" installers fetch release metadata over the network and
# fail transiently on shared CI runner IPs; retry a bounded number of times,
# then fail loudly naming the URL.
run_remote_installer() {
	local url="$1"
	shift
	local attempt
	for attempt in 1 2 3; do
		if curl -fsSL "$url" | bash -s -- "$@"; then
			return 0
		fi
		gum_warning "Installer from $url failed (attempt $attempt of 3); retrying in 10 seconds..."
		sleep 10
	done
	gum_error "Installer from $url failed 3 times. Check network access and the URL."
	return 1
}

install_on_brew_or_mac() {
	local linux_package=$1
	local mac_package=${2:-$1} # Use first arg if second not provided

	if [[ "$OS_TYPE" == "linux" ]]; then
		apt_install "$linux_package"
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install "$mac_package"
	fi
}

# Prepend the common user bin dirs to PATH whether or not they exist yet, so a
# re-run of setup.sh finds tools installed on a previous run (~/.cargo/bin etc.)
# instead of reinstalling them. Deduplicated; safe to call more than once.
bootstrap_path() {
	local -a dirs=(
		"$HOME/bin"
		"$HOME/.local/bin"
		"$HOME/.cargo/bin"
		"$HOME/go/bin"
		"$HOME/.opencode/bin" # opencode installer target
		"$HOME/.bun/bin"
	)
	# newest installed nvm node bin, if any
	local node_bin
	node_bin="$(find "$HOME/.nvm/versions/node" -maxdepth 2 -type d -name bin 2>/dev/null | sort -V | tail -n1)"
	[[ -n "$node_bin" ]] && dirs+=("$node_bin")

	local dir
	for dir in "${dirs[@]}"; do
		case ":$PATH:" in
		*":$dir:"*) ;;              # already present
		*) PATH="$dir:$PATH" ;;
		esac
	done
	export PATH
}

# Clone <url> into <target> so a mid-clone kill can never leave a partial dir
# that a later dir-guarded re-run would mistake for a finished install. Clones
# into <target>.partial and renames into place only on success, clearing any
# stale .partial first. Any extra args (e.g. --recursive, --depth 1) pass through
# to git clone. Idempotent: a target that is already a git checkout is left alone.
git_clone_atomic() {
	local url="$1" target="$2"
	shift 2
	if [[ -d "$target/.git" ]]; then
		gum_dim "git_clone_atomic: $target already cloned; skipping."
		return 0
	fi
	# A leftover non-git dir or a stale .partial from a killed run must not block us.
	rm -rf "$target" "$target.partial"
	mkdir -p "$(dirname "$target")"
	if git clone "$@" "$url" "$target.partial"; then
		mv "$target.partial" "$target"
	else
		rm -rf "$target.partial"
		gum_error "git_clone_atomic: failed to clone $url into $target"
		return 1
	fi
}

# On Linux, register every third-party apt repo the installer needs ONCE and run
# a single `apt-get update`, instead of each install function adding its own repo
# and updating (which cost 8-9 updates per run). Idempotent: a repo whose source
# list already exists is skipped. No-op on macOS.
ensure_apt_repos() {
	[[ "$OS_TYPE" != "linux" ]] && return 0
	gum_info "Configuring apt repositories..."
	# A SIGKILL during an earlier apt run can leave dpkg half-configured, which
	# makes every later apt_install fail with "dpkg was interrupted". Heal it up
	# front so a resume after a mid-run kill can complete. No-op when nothing is
	# pending.
	sudo dpkg --configure -a 2>/dev/null || true
	sudo mkdir -p /etc/apt/keyrings

	# add-apt-repository (from software-properties-common) is needed for the PPAs
	if ! command_exists add-apt-repository; then
		sudo env DEBIAN_FRONTEND=noninteractive apt-get update
		apt_install software-properties-common
	fi

	# Go backports PPA (newer golang than the Ubuntu archive ships)
	if ! grep -rqsE 'golang-backports' /etc/apt/sources.list.d /etc/apt/sources.list 2>/dev/null; then
		sudo env DEBIAN_FRONTEND=noninteractive add-apt-repository -y --no-update ppa:longsleep/golang-backports
	fi

	# Helix editor PPA (preferred over snap; avoids snapd-restart stalls)
	if ! grep -rqsE 'maveonair|helix-editor' /etc/apt/sources.list.d /etc/apt/sources.list 2>/dev/null; then
		sudo env DEBIAN_FRONTEND=noninteractive add-apt-repository -y --no-update ppa:maveonair/helix-editor
	fi

	# Charm apt repo (gum)
	if [[ ! -f /etc/apt/sources.list.d/charm.list ]]; then
		curl -fsSL https://repo.charm.sh/apt/gpg.key | sudo gpg --dearmor -o /etc/apt/keyrings/charm.gpg
		echo "deb [signed-by=/etc/apt/keyrings/charm.gpg] https://repo.charm.sh/apt/ * *" | sudo tee /etc/apt/sources.list.d/charm.list >/dev/null
	fi

	# GitHub CLI apt repo
	if [[ ! -f /etc/apt/sources.list.d/github-cli.list ]]; then
		curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
		sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
		echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
	fi

	# the single authoritative update, now that every repo is registered
	sudo env DEBIAN_FRONTEND=noninteractive apt-get update

	# A C toolchain is required to compile the one remaining source build
	# (simple-completion-language-server) and the custom helix grammar. install_zsh
	# installs build-essential too, but it is skipped whenever zsh is already
	# present (bare cloud images and CI containers ship zsh), so ensure it here.
	command_exists cc || apt_install build-essential
	gum_success "apt repositories configured."
}

# Download a prebuilt binary from a GitHub release, pick the asset for the
# current OS/arch, extract it (tar.gz/tar.xz/tar.bz2/zip/bare .gz/bare binary)
# and install <binary-name> to ~/.local/bin. Prefers `gh`, falls back to the
# GitHub API + curl. Fails loud naming the repo and assets seen when nothing
# matches. Usage: install_github_release <owner/repo> <binary-name> <asset-regex>
install_github_release() {
	local repo="$1" binary="$2" caller_re="${3:-.}"
	local os_re arch_re
	case "$(uname -s)" in
	Linux) os_re='linux' ;;
	Darwin) os_re='darwin|apple-darwin|macos|osx' ;;
	*)
		gum_error "install_github_release: unsupported OS $(uname -s)"
		return 1
		;;
	esac
	case "$(uname -m)" in
	x86_64 | amd64) arch_re='x86_64|amd64|x64' ;;
	aarch64 | arm64) arch_re='aarch64|arm64' ;;
	*)
		gum_error "install_github_release: unsupported arch $(uname -m)"
		return 1
		;;
	esac

	# only trust `gh` when it is actually authenticated; otherwise go straight
	# to the unauthenticated GitHub API so a bare command-substitution failure
	# can never abort the script under `set -e`
	local gh_ok=0
	if command_exists gh && gh auth status >/dev/null 2>&1; then
		gh_ok=1
	fi

	# pass a token if one is available so CI runners don't hit the 60 req/hr
	# unauthenticated rate limit (no extra requests are added either way)
	local -a curl_auth=()
	local gh_token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
	if [[ -n "$gh_token" ]]; then
		curl_auth=(-H "Authorization: Bearer $gh_token")
	fi

	# list every asset name in the latest release
	local assets="" api_body=""
	if [[ "$gh_ok" == 1 ]]; then
		assets="$(gh release view --repo "$repo" --json assets -q '.assets[].name' 2>/dev/null || true)"
	fi
	if [[ -z "$assets" ]]; then
		api_body="$(curl -fsSL "${curl_auth[@]}" "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null || true)"
		# strip everything before the "assets" array so the release's own
		# top-level "name" field (the release title) can never be picked up
		# alongside the per-asset "name" fields
		assets="$(printf '%s' "${api_body#*\"assets\":}" | grep -oE '"name":[[:space:]]*"[^"]+"' | sed -E 's/.*"([^"]+)"$/\1/' || true)"
	fi
	if [[ -z "$assets" ]]; then
		gum_error "install_github_release: could not list release assets for $repo (gh unavailable/unauthenticated and the GitHub API returned nothing)"
		return 1
	fi

	# keep only assets for this OS+arch, drop checksums/signatures/packages/docs
	local candidates
	candidates="$(printf '%s\n' "$assets" | grep -Ei "($os_re)" | grep -Ei "($arch_re)" | grep -Ei "$caller_re" | grep -viE 'sha256|sha512|checksum|\.sbom|\.sig|sigstore|\.rpm|\.deb|\.apk|\.txt|no_libgit' || true)"
	if [[ -z "$candidates" ]]; then
		gum_error "install_github_release: no asset for $(uname -s)/$(uname -m) in $repo. Assets seen: $(printf '%s' "$assets" | tr '\n' ' ')"
		return 1
	fi

	# score candidates: prefer tarballs > zip > bare .gz > bare binary; nudge musl
	local best="" best_score=-1 name score
	while IFS= read -r name; do
		[[ -z "$name" ]] && continue
		case "$name" in
		*.tar.gz | *.tgz) score=40 ;;
		*.tar.xz) score=35 ;;
		*.tar.bz2) score=30 ;;
		*.zip) score=20 ;;
		*.gz) score=15 ;;
		*) score=10 ;;
		esac
		[[ "$name" == *musl* ]] && score=$((score + 5))
		if ((score > best_score)); then
			best_score=$score
			best="$name"
		fi
	done <<<"$candidates"

	gum_info "Installing $binary from $repo release asset $best..."
	local tmp
	tmp="$(mktemp -d)"
	if [[ "$gh_ok" == 1 ]]; then
		gh release download --repo "$repo" --pattern "$best" --dir "$tmp" --clobber || {
			gum_error "install_github_release: gh download failed for $repo ($best)"
			rm -rf "$tmp"
			return 1
		}
	else
		# reuse the release JSON already fetched above when possible, so the
		# curl fallback never costs more than the single API call used to
		# list assets (stays well under the 60 req/hr unauthenticated cap)
		if [[ -z "$api_body" ]]; then
			api_body="$(curl -fsSL "${curl_auth[@]}" "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null || true)"
		fi
		# escape regex metacharacters in $best so the match can only resolve
		# the url for the exact asset name chosen above
		local best_re
		best_re="$(printf '%s' "$best" | sed -E 's/[.[\*^$()+?{|]/\\&/g')"
		local url
		url="$(printf '%s' "${api_body#*\"assets\":}" | grep -oE '"browser_download_url":[[:space:]]*"[^"]+/'"$best_re"'"' | sed -E 's/.*"([^"]+)"$/\1/' | head -1 || true)"
		if [[ -z "$url" ]]; then
			gum_error "install_github_release: no download url for $best in $repo"
			rm -rf "$tmp"
			return 1
		fi
		curl -fsSL "$url" -o "$tmp/$best" || {
			gum_error "install_github_release: curl failed for $url"
			rm -rf "$tmp"
			return 1
		}
	fi

	# extract into $tmp; drop the archive afterward so it is not picked as "largest"
	local file="$tmp/$best"
	case "$best" in
	*.tar.gz | *.tgz)
		tar -xzf "$file" -C "$tmp" || {
			gum_error "install_github_release: failed to extract $best"
			rm -rf "$tmp"
			return 1
		}
		rm -f "$file"
		;;
	*.tar.xz)
		tar -xJf "$file" -C "$tmp" || {
			gum_error "install_github_release: failed to extract $best"
			rm -rf "$tmp"
			return 1
		}
		rm -f "$file"
		;;
	*.tar.bz2)
		tar -xjf "$file" -C "$tmp" || {
			gum_error "install_github_release: failed to extract $best"
			rm -rf "$tmp"
			return 1
		}
		rm -f "$file"
		;;
	*.zip)
		unzip -qo "$file" -d "$tmp" || {
			gum_error "install_github_release: failed to unzip $best"
			rm -rf "$tmp"
			return 1
		}
		rm -f "$file"
		;;
	*.gz)
		gunzip -f "$file" || { # leaves the decompressed binary in $tmp
			gum_error "install_github_release: failed to gunzip $best"
			rm -rf "$tmp"
			return 1
		}
		;;
	*) : ;; # bare binary already at $file
	esac

	# locate the binary: exact name first, else the largest regular file
	local found
	found="$(find "$tmp" -type f -name "$binary" 2>/dev/null | head -1)"
	[[ -z "$found" ]] && found="$(find "$tmp" -type f -exec ls -S {} + 2>/dev/null | head -1)"
	if [[ -z "$found" ]]; then
		gum_error "install_github_release: no binary found after extracting $best from $repo"
		rm -rf "$tmp"
		return 1
	fi

	mkdir -p "$HOME/.local/bin"
	install -m 0755 "$found" "$HOME/.local/bin/$binary" 2>/dev/null || {
		chmod +x "$found"
		mv -f "$found" "$HOME/.local/bin/$binary"
	}
	rm -rf "$tmp"
	gum_success "$binary installed to ~/.local/bin."
}

install_if_missing() {
	local command_name=$1
	local install_function=$2

	if ! command_exists "$command_name"; then
		gum_dim "$command_name is not installed. Installing $command_name..."
		local __start=$SECONDS
		$install_function
		local __elapsed=$((SECONDS - __start))
		gum_success "$command_name installed successfully (${__elapsed}s)."
		# Machine-parseable timing marker for the CI duration table (Feature 5).
		printf 'TIMING\t%d\t%s\n' "$__elapsed" "$command_name"
	else
		gum_dim "$command_name is already installed."
	fi
}

install_if_dir_missing() {
	local dir_path=$1
	local install_function=$2

	if [ ! -d "$dir_path" ]; then
		gum_dim "Directory $dir_path does not exist. Installing..."
		local __start=$SECONDS
		$install_function
		local __elapsed=$((SECONDS - __start))
		gum_success "Installation completed successfully (${__elapsed}s)."
		printf 'TIMING\t%d\t%s\n' "$__elapsed" "$install_function"
	else
		gum_dim "$dir_path is already installed."
	fi
}

install_dotfiles() {

	mkdir -p "$HOME"/bin
	mkdir -p "$HOME/dev/projects"
	mkdir -p "$HOME/.config/helix"
	mkdir -p "$HOME/.config/htop"
	mkdir -p "$HOME/.config/gh-dash"
	mkdir -p "$HOME/.config/ghostty"
	mkdir -p "$HOME/.local/bin"
	mkdir -p "$HOME/.claude/plugins/store"
	mkdir -p "$HOME/.codex"
	mkdir -p "$HOME/.omp/agent"
	mkdir -p "$HOME/.gemini"
	mkdir -p "$HOME/.gemini/antigravity-cli"
	if [[ "$OS_TYPE" == "mac" ]]; then
		mkdir -p "$HOME/Library/Application Support/iTerm2/DynamicProfiles"
	fi
	# chmod bash files
	find "$HOME/dotfiles" -name "*.sh" -type f -exec chmod +x {} \;
	touch "$HOME/dotfiles/local/.local_env.sh"

	gum_dim "Creating symbolic links..."

	# Define base paths
	local dotfiles="$HOME/dotfiles"
	local bin="$HOME/bin"
	local home="$HOME"

	# Ensure TPM is installed
	local tpm_dir="$HOME/.tmux/plugins/tpm"

	# Targets we always want to match the repo source (delete existing non-matching
	# file/dir and re-symlink). This keeps managed agent config idempotent.
	declare -a force_replace_targets=(
		"$home/.claude/agents"
		"$home/.claude/commands"
		"$home/.claude/hooks"
		"$home/.claude/skills"
		"$home/.claude/CLAUDE.md"
		"$home/.claude/settings.json"
		"$home/.claude/statusline.sh"
		"$home/.claude/mods"
		"$home/.claude/plugins/store/skins_hellosverre-mods-8037c34839ba.json"
		"$home/.codex/agents"
		"$home/.codex/hooks"
		"$home/.codex/skills"
		"$home/.codex/AGENTS.md"
		"$home/.codex/config.toml"
		"$home/.codex/hooks.json"
		"$home/.omp/agent/config.yml"
		"$home/.config/gh-dash/config.yml"
		"$home/.gemini/antigravity-cli/agents"
		"$home/.gemini/antigravity-cli/hooks"
		"$home/.gemini/antigravity-cli/skills"
		"$home/.gemini/antigravity-cli/settings.json"
		"$home/.gemini/antigravity-cli/hooks.json"
		"$home/.gemini/antigravity-cli/statusline.sh"
		"$home/.gemini/AGENTS.md"
	)

	if [ ! -d "$tpm_dir" ]; then
		gum_info "Installing tmux plugin manager (tpm)..."
		install_tpm
	fi

	array_contains() {
		local needle="$1"
		shift
		for item in "$@"; do
			if [[ "$item" == "$needle" ]]; then
				return 0
			fi
		done
		return 1
	}

	should_force_link() {
		local target="$1"
		if array_contains "$target" "${force_replace_targets[@]}"; then
			return 0
		fi
		return 1
	}

	ensure_symlink() {
		local source="$1"
		local target="$2"
		local force_link="$3"

		# Check if target already exists and points to the correct source
		if [ -L "$target" ] && [ "$(readlink -f "$target")" = "$(readlink -f "$source")" ]; then
			gum_dim "Symlink already exists: $(basename "$source") -> $target"
			return 0
		fi

		gum_info "Linking $(basename "$source") to $target"

		if [[ "$force_link" == "true" ]]; then
			if [ -e "$target" ] || [ -L "$target" ]; then
				gum_warning "Replacing existing path at $target (will re-symlink to $source)"
				rm -rf "$target"
			fi
			ln -sf "$source" "$target"
			return 0
		fi

		# Only remove if it's a broken symlink
		if [ -L "$target" ] && [ ! -e "$target" ]; then
			rm -f "$target"
		fi

		# Create symlink only if target doesn't exist
		if [ ! -e "$target" ]; then
			ln -sf "$source" "$target"
			return 0
		fi

		gum_warning "Warning: $target already exists and is not a symlink to $source"
	}

	# Create an array of source:target pairs
	declare -a file_pairs=(
		# Symlink entire tools directory to $HOME
		"$dotfiles/tools:$home/tools"

		# Preview files
		"$dotfiles/preview/fzf-preview.sh:$bin/fzf-preview"
		"$dotfiles/preview/torch-preview.py:$bin/torch-preview"
		"$dotfiles/preview/npy-preview.py:$bin/npy-preview"
		"$dotfiles/preview/feather-preview.py:$bin/feather-preview"
		"$dotfiles/preview/arrow-preview.py:$bin/arrow-preview"
		"$dotfiles/preview/table-preview.sh:$bin/table-preview"
		"$dotfiles/preview/pkl-preview.py:$bin/pkl-preview"
		"$dotfiles/preview/onnx-preview.py:$bin/onnx-preview"

		# Agent monitoring (repo + clone come from ~/.config/agents/env, never from these public files)
		"$dotfiles/agents/agents:$bin/agents"
		"$dotfiles/agents/agent-peek:$bin/agent-peek"
		"$dotfiles/agents/agent-render:$bin/agent-render"
		"$dotfiles/agents/agent-sources:$bin/agent-sources"
		"$dotfiles/agents/actions-render:$bin/actions-render"
		"$dotfiles/agents/agent-health:$bin/agent-health"

		# iTerm2 SSH theme switcher
		"$dotfiles/iterm2/ssh-themes/switch-ssh-theme:$bin/switch-ssh-theme"

		# editor dotfiles
		"$dotfiles/tmux/.tmux.conf:$home/.tmux.conf"
		"$dotfiles/ghostty/config:$home/.config/ghostty/config"
		"$dotfiles/tmux/catppuccin-mocha-vibrant.sh:$home/.config/tmux/catppuccin-mocha-vibrant.sh"
		"$dotfiles/tmux/catppuccin-macchiato-vibrant.sh:$home/.config/tmux/catppuccin-macchiato-vibrant.sh"
		"$dotfiles/editors/.vimrc:$home/.vimrc"

		# linters dotfiles
		"$dotfiles/linters/lint:$bin/lint"
		"$dotfiles/linters/.pylintrc:$home/.pylintrc"
		"$dotfiles/linters/.sourcery.yaml:$home/.sourcery.yaml"

		# Shell dotfiles
		"$dotfiles/fzf/.fzf-config.zsh:$home/.fzf-config.zsh"
		"$dotfiles/fzf/.fzf.bash:$home/.fzf.bash"
		"$dotfiles/fzf/.fzf.zsh:$home/.fzf.zsh"
		"$dotfiles/fzf/.fzf-env.zsh:$home/.fzf-env.zsh"
		"$dotfiles/fzf/fzf-history-delete.zsh:$home/.fzf-history-delete.zsh"

		# Shell dotfiles
		"$dotfiles/shell/.p10k.zsh:$home/.p10k.zsh"
		"$dotfiles/shell/.aliases-and-envs.zsh:$home/.aliases-and-envs.zsh"
		"$dotfiles/shell/.paths.zsh:$home/.paths.zsh"
		"$dotfiles/shell/.bash_logout:$home/.bash_logout"
		"$dotfiles/shell/.bash_profile:$home/.bash_profile"
		"$dotfiles/shell/.bashrc:$home/.bashrc"
		"$dotfiles/shell/.zlogin:$home/.zlogin"
		"$dotfiles/shell/.zlogout:$home/.zlogout"
		"$dotfiles/shell/.zpreztorc:$home/.zpreztorc"
		"$dotfiles/shell/.zprofile:$home/.zprofile"
		"$dotfiles/shell/.profile:$home/.profile"
		"$dotfiles/shell/.zshenv:$home/.zshenv"
		"$dotfiles/shell/.zshrc:$home/.zshrc"
		"$dotfiles/shell/lscolors.sh:$home/lscolors.sh"
		"$dotfiles/shell/helper_functions.sh:$home/helper_functions.sh"
		"$dotfiles/shell/gum_utils.sh:$home/gum_utils.sh"
		"$dotfiles/shell/update_startup.sh:$home/update_startup.sh"

		# local dotfiles
		"$dotfiles/local/.local_env.sh:$home/.local_env.sh"
		"$dotfiles/local/.secrets:$home/.secrets"

		# helix
		"$dotfiles/editors/hx_languages.toml:$home/.config/helix/languages.toml"
		"$dotfiles/editors/hx_config.toml:$home/.config/helix/config.toml"
		"$dotfiles/editors/hx_themes:$home/.config/helix/themes"

		# gh-dash
		"$dotfiles/gh-dash/config.yml:$home/.config/gh-dash/config.yml"

		# ghostty
		"$dotfiles/ghostty/config:$home/.config/ghostty/config"

		# claude directories and files (symlink contents to ~/.claude)
		# NOTE: plugins/ is NOT symlinked - it contains machine-specific paths
		"$dotfiles/maintained_global_claude/agents:$home/.claude/agents"
		"$dotfiles/maintained_global_claude/commands:$home/.claude/commands"
		"$dotfiles/maintained_global_claude/hooks:$home/.claude/hooks"
		"$dotfiles/maintained_global_claude/skills:$home/.claude/skills"
		"$dotfiles/maintained_global_claude/settings.json:$home/.claude/settings.json"
		"$dotfiles/maintained_global_claude/statusline.sh:$home/.claude/statusline.sh"
		"$dotfiles/maintained_global_claude/mods:$home/.claude/mods"
		"$dotfiles/maintained_global_claude/plugin-store/skins_hellosverre-mods-8037c34839ba.json:$home/.claude/plugins/store/skins_hellosverre-mods-8037c34839ba.json"
		"$dotfiles/maintained_global_claude/CLAUDE.md:$home/.claude/CLAUDE.md"
		"$dotfiles/codex/agents:$home/.codex/agents"
		"$dotfiles/codex/hooks:$home/.codex/hooks"
		"$dotfiles/codex/skills:$home/.codex/skills"
		"$dotfiles/codex/AGENTS.md:$home/.codex/AGENTS.md"
		"$dotfiles/codex/hooks.json:$home/.codex/hooks.json"

		# OMP settings; runtime databases, sessions, logs, caches, auth, and install ID stay local.
		"$dotfiles/omp/agent/config.yml:$home/.omp/agent/config.yml"

		# agy directories and files (symlink contents to ~/.gemini/antigravity-cli)
		"$dotfiles/maintained_global_agy/agents:$home/.gemini/antigravity-cli/agents"
		"$dotfiles/maintained_global_agy/hooks:$home/.gemini/antigravity-cli/hooks"
		"$dotfiles/maintained_global_agy/skills:$home/.gemini/antigravity-cli/skills"
		"$dotfiles/maintained_global_agy/settings.json:$home/.gemini/antigravity-cli/settings.json"
		"$dotfiles/maintained_global_agy/hooks.json:$home/.gemini/antigravity-cli/hooks.json"
		"$dotfiles/maintained_global_agy/statusline.sh:$home/.gemini/antigravity-cli/statusline.sh"
		"$dotfiles/maintained_global_agy/AGENTS.md:$home/.gemini/AGENTS.md"

		# codex config
		"$dotfiles/codex/config.toml:$home/.codex/config.toml"

		# mutt/neomutt configuration
		"$dotfiles/mutt/muttrc:$home/.config/mutt/muttrc"
		"$dotfiles/mutt/mailcap:$home/.config/mutt/mailcap"
		"$dotfiles/mutt/styles.muttrc:$home/.config/mutt/styles.muttrc"
		"$dotfiles/mutt/keys:$home/.config/mutt/keys"
		"$dotfiles/mutt/accounts:$home/.config/mutt/accounts"

		# mutt helper scripts
		"$dotfiles/mutt/scripts/mailsync:$bin/mailsync"
		"$dotfiles/mutt/scripts/mailsync-daemon:$bin/mailsync-daemon"
		"$dotfiles/mutt/scripts/beautiful_html_render:$bin/beautiful_html_render"
		"$dotfiles/mutt/scripts/mutt-trim:$bin/mutt-trim"
		"$dotfiles/mutt/scripts/mutt-viewical:$bin/mutt-viewical"
		"$dotfiles/mutt/scripts/render-calendar-attachment.py:$bin/render-calendar-attachment.py"

		# mutt supporting configs (isyncrc at correct path for mbsync)
		"$dotfiles/mutt/isync/mbsyncrc:$home/.config/isync/mbsyncrc"
		"$dotfiles/mutt/msmtp/config:$home/.config/msmtp/config"
		"$dotfiles/mutt/notmuch/notmuchrc:$home/.config/notmuch/notmuchrc"

		# mutt secrets (local file, git-ignored)
		"$dotfiles/local/.mutt_secrets:$home/.mutt_secrets"
	)

	# The one interactive step of the whole setup: back up pre-existing shell rc files
	backup_conflicting_rc_files "${file_pairs[@]}"

	# maintained_global_agy is git-ignored and local-only: skip its links on
	# machines that do not have it instead of aborting setup on a failed ln.
	local agy_dir="$dotfiles/maintained_global_agy"
	if [ ! -d "$agy_dir" ]; then
		gum_warning "Skipping agy links: $agy_dir does not exist on this machine"
	fi

	# Create all symlinks in a single loop
	for pair in "${file_pairs[@]}"; do
		source="${pair%%:*}"
		target="${pair#*:}"
		if [[ "$source" == "$agy_dir"/* && ! -d "$agy_dir" ]]; then
			continue
		fi

		# Ensure the parent directory exists for any target we link.
		mkdir -p "$(dirname "$target")"

		local force_link="false"
		if should_force_link "$target"; then
			force_link="true"
		fi
		ensure_symlink "$source" "$target" "$force_link"

	done

	# Symlink local (machine-specific, git-ignored) skills into every managed agent skill tree.
	local local_skills_dir="$dotfiles/local/local_skills"
	if [ -d "$local_skills_dir" ]; then
		for skill_dir in "$local_skills_dir"/*/; do
			[ -d "$skill_dir" ] || continue
			skill_name="$(basename "$skill_dir")"
			ensure_symlink "$skill_dir" "$dotfiles/maintained_global_claude/skills/$skill_name" "false"
			ensure_symlink "$skill_dir" "$dotfiles/codex/skills/$skill_name" "false"
			if [ -d "$agy_dir/skills" ]; then
				ensure_symlink "$skill_dir" "$agy_dir/skills/$skill_name" "false"
			fi
		done
	fi

	# htop: OS-specific variant (macOS has no procfs, so it lacks the
	# DiskIO/NetworkIO meters and IO_*/M_SHARE fields the Linux config has).
	# See htop/README.md for the field-ID provenance.
	local htop_source="$dotfiles/htop/htoprc.linux"
	if [[ "$(uname -s)" == "Darwin" ]]; then
		htop_source="$dotfiles/htop/htoprc.macos"
	fi
	# A past `sudo htop` leaves ~/.config/htop owned by root, which makes the
	# replace below die with a bare "Permission denied". Name the fix instead.
	local htop_dir="$home/.config/htop"
	if [[ -e "$htop_dir" && ! -O "$htop_dir" ]]; then
		gum_error "$htop_dir is owned by $(ls -ld "$htop_dir" | awk '{print $3}'), not $USER (usually left by 'sudo htop'). Fix: sudo chown -R \"$USER\" \"$htop_dir\" && ./setup.sh"
		return 1
	fi
	ensure_symlink "$htop_source" "$htop_dir/htoprc" "true"

}

install_local_dotfiles() {
	mkdir -p "$HOME/dotfiles/local"
	touch "$HOME/dotfiles/local/.local_env.sh"
	touch "$HOME/dotfiles/local/.secrets"
}

generate_plugin_configs() {
	local plugins_dir="$HOME/dotfiles/maintained_global_claude/plugins"
	local templates=(
		"known_marketplaces.json"
		"installed_plugins.json"
	)

	gum_dim "Generating plugin configuration files from templates..."

	for template_name in "${templates[@]}"; do
		local template_file="${plugins_dir}/${template_name}.template"
		local output_file="${plugins_dir}/${template_name}"

		if [ -f "$template_file" ]; then
			# Replace __HOME__ with actual home directory
			# Use a temp file and then move to avoid noclobber issues
			local temp_file="${output_file}.tmp"
			sed "s|__HOME__|$HOME|g" "$template_file" >"$temp_file"
			mv -f "$temp_file" "$output_file"
			gum_dim "  ✓ Generated $template_name"
		else
			gum_warning "  ⚠ Template not found: $template_file"
		fi
	done

	gum_success "Plugin configuration files generated successfully"
}

# Args: source:target pairs (as in install_dotfiles). Finds shell rc targets that
# are real files/dirs (not already a symlink), asks ONCE, and mv's each to
# <target>.pre-dotfiles.<timestamp> so ensure_symlink can link cleanly. Never rm.
backup_conflicting_rc_files() {
	local pair target tilde="~"
	local -a conflicts=()
	for pair in "$@"; do
		target="${pair#*:}"
		[[ "$(dirname "$target")" == "$HOME" ]] || continue
		case "$(basename "$target")" in
		.zshrc | .zprofile | .zshenv | .bashrc | .bash_profile | .p10k.zsh | .zpreztorc) ;;
		*) continue ;;
		esac
		[[ -L "$target" ]] && continue
		[[ -e "$target" ]] || continue
		conflicts+=("$target")
	done
	((${#conflicts[@]})) || return 0

	local prompt="Back up your existing ${conflicts[*]/#$HOME/$tilde} and replace with the dotfiles version?"
	if ((${#conflicts[@]} > 1)); then
		prompt="Back up your existing shell files (${conflicts[*]/#$HOME/$tilde}) and replace with the dotfiles version?"
	fi
	local ts
	ts="$(date +%Y%m%d-%H%M%S)"
	if ! gum_confirm "$prompt"; then
		gum_warning "Keeping your existing files: the dotfiles shell config will NOT load."
		gum_warning "To switch later: mv ~/.zshrc ~/.zshrc.pre-dotfiles.$ts && ./setup.sh"
		return 0
	fi

	for target in "${conflicts[@]}"; do
		mv "$target" "$target.pre-dotfiles.$ts"
		gum_info "Backed up ${target/#$HOME/$tilde} to ${target/#$HOME/$tilde}.pre-dotfiles.$ts"
		gum_info "  Restore: mv ${target/#$HOME/$tilde}.pre-dotfiles.$ts ${target/#$HOME/$tilde}"
	done
	gum_info "Personal additions can go in ~/dotfiles/local/.local_env.sh (sourced by our .zshrc)."
}

# Install Xcode Command Line Tools without the GUI dialog (softwareupdate route).
install_xcode_clt_headless() {
	local marker="/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress"
	local label
	touch "$marker"
	label="$(softwareupdate -l 2>/dev/null | sed -n 's/^[ *]*Label: *\(Command Line Tools.*\)$/\1/p' | sort -V | tail -n1)"
	if [[ -z "$label" ]]; then
		rm -f "$marker"
		gum_error "Could not find a 'Command Line Tools' update via softwareupdate -l. Run: xcode-select --install"
		return 1
	fi
	if ! sudo softwareupdate -i "$label" --verbose; then
		rm -f "$marker"
		gum_error "softwareupdate failed installing '$label'. Run: xcode-select --install"
		return 1
	fi
	rm -f "$marker"
	if ! xcode-select -p &>/dev/null; then
		gum_error "Command Line Tools still missing after install."
		return 1
	fi
}

install_homebrew() {
	# Ensure Xcode Command Line Tools are installed (Homebrew prerequisite)
	if ! xcode-select -p &>/dev/null; then
		gum_info "Installing Xcode Command Line Tools (required for Homebrew)..."
		install_xcode_clt_headless || return 1
		gum_success "Xcode Command Line Tools installed."
	fi

	# Accept Xcode license if xcodebuild is present
	if command_exists xcodebuild; then
		sudo xcodebuild -license accept 2>/dev/null || true
	fi

	# NONINTERACTIVE=1 skips the installer's "Press RETURN" prompt
	NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

	# Put brew on PATH for the current session (Apple Silicon: /opt/homebrew, Intel: /usr/local)
	local prefix
	for prefix in /opt/homebrew /usr/local; do
		if [[ -x "$prefix/bin/brew" ]]; then
			eval "$("$prefix/bin/brew" shellenv)"
			break
		fi
	done

	# Verify installation
	if ! command_exists brew; then
		gum_error "Homebrew installation failed. Try installing manually: https://brew.sh"
		return 1
	fi
}

install_zsh() {
	gum_info "Installing zsh, build-essential, and vim..."
	if [[ "$OS_TYPE" == "linux" ]]; then
		apt_install zsh build-essential vim libjpeg-dev zlib1g-dev
		sudo chsh -s "$(command -v zsh)" "$USER"
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install zsh vim
		sudo chsh -s "$(command -v zsh)" "$USER"
	fi
	gum_success "zsh installed. Restart your shell to use it."
}

install_cargo() {
	curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
	source "$HOME/.cargo/env"
}

install_sccache() {
	install_on_brew_or_mac "sccache"

	local cargo_config="$HOME/.cargo/config.toml"
	mkdir -p "$HOME/.cargo"

	if [[ -f "$cargo_config" ]] && grep -q "rustc-wrapper" "$cargo_config"; then
		gum_dim "sccache already wired into $cargo_config."
		return 0
	fi

	if [[ -f "$cargo_config" ]] && grep -q "^\[build\]" "$cargo_config"; then
		# Insert the key into the existing [build] table rather than
		# appending a duplicate header (which some TOML parsers reject).
		awk '{print} /^\[build\]/ && !done {print "rustc-wrapper = \"sccache\""; done=1}' "$cargo_config" >"${cargo_config}.tmp"
		mv "${cargo_config}.tmp" "$cargo_config"
	else
		printf '\n[build]\nrustc-wrapper = "sccache"\n' >>"$cargo_config"
	fi

	gum_success "sccache wired into $cargo_config as rustc-wrapper."
}

install_uv() {
	run_remote_installer https://astral.sh/uv/install.sh
	export PATH="$HOME/.local/bin:$PATH"
}

install_tealdeer() {
	# Prebuilt binary from dbrgn/tealdeer releases (asset is a bare binary named
	# tealdeer-<os>-<arch>; install_github_release renames it to the tldr command).
	install_github_release dbrgn/tealdeer tldr 'tealdeer-'
	tldr --update
}

install_npm() {
	export NVM_DIR="$HOME/.nvm"
	[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
	if ! command_exists npm; then
		gum_error "npm not found after loading nvm. Ensure install_nvm ran successfully."
		return 1
	fi
	gum_dim "npm is available via nvm ($(npm --version))."
}

install_go() {
	if [[ "$OS_TYPE" == "linux" ]]; then
		# golang-backports PPA is registered by ensure_apt_repos
		apt_install golang-go
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install go
	fi
}

install_fzf() {
	# Prebuilt binary from junegunn/fzf releases to ~/.local/bin. Shell
	# integration (key bindings + completion) comes from `fzf --zsh` at shell
	# startup (see shell/.zshrc), so no ~/.fzf git clone is needed any more.
	install_github_release junegunn/fzf fzf 'fzf-'
}

install_helix() {
	# Install the helix binary only. Grammars are handled once, separately, by
	# install_helix_grammars() (called from setup.sh after this).
	if [[ "$OS_TYPE" == "linux" ]]; then
		# Prefer the PPA (registered by ensure_apt_repos); snap only as fallback
		# because snapd restarts stall unattended bootstraps.
		if command_exists apt-get; then
			apt_install helix
		elif command_exists snap; then
			sudo snap install --classic helix
		else
			gum_error "install_helix: neither apt-get nor snap is available"
			return 1
		fi
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install helix
	fi
}

# Build ONLY the custom tree-sitter grammars (the [[grammar]] source overrides in
# editors/hx_languages.toml, restricted by its `use-grammars = { only = [...] }`).
# The ~245 stock grammars ship prebuilt in the packaged helix runtime (brew:
# libexec/runtime, apt: /usr/lib/helix/runtime) and load at runtime via helix's
# runtime-dir merge, so we no longer fetch+compile 150+ grammars on every fresh
# install. Consolidates the former install_helix grammar block + update_helix_grammars
# into one function. Idempotent, and fails loud if hx is missing or a custom
# grammar does not build.
install_helix_grammars() {
	if ! command_exists hx; then
		gum_error "install_helix_grammars: hx is not installed; install helix first"
		return 1
	fi

	local langs="$HOME/.config/helix/languages.toml"
	local grammar_dir="$HOME/.config/helix/runtime/grammars"

	# Custom grammars = the [[grammar]] override names in languages.toml.
	local -a custom=()
	local g
	while IFS= read -r g; do
		[[ -n "$g" ]] && custom+=("$g")
	done < <(awk '/^\[\[grammar\]\]/{f=1;next} f&&/^name/{gsub(/^name[[:space:]]*=[[:space:]]*"/,"");gsub(/".*/,"");print;f=0}' "$langs" 2>/dev/null)

	if [[ ${#custom[@]} -eq 0 ]]; then
		gum_dim "No custom helix grammars declared; stock grammars come from the package."
		return 0
	fi

	# Idempotent: skip when every custom grammar is already built.
	local need=0
	for g in "${custom[@]}"; do
		[[ -f "$grammar_dir/$g.so" ]] || need=1
	done
	if [[ "$need" -eq 0 ]]; then
		gum_dim "Helix custom grammars already built (${custom[*]})."
		return 0
	fi

	gum_info "Building custom helix grammars (${custom[*]}); stock grammars come prebuilt from the package..."
	GIT_TERMINAL_PROMPT=0 hx --grammar fetch || gum_warning "hx --grammar fetch reported errors (non-custom grammars are skipped by use-grammars.only)"
	GIT_TERMINAL_PROMPT=0 hx --grammar build || gum_warning "hx --grammar build reported errors"

	# Verify every custom grammar actually built; fail loud otherwise.
	local -a not_built=()
	for g in "${custom[@]}"; do
		[[ -f "$grammar_dir/$g.so" ]] || not_built+=("$g")
	done
	if [[ ${#not_built[@]} -gt 0 ]]; then
		gum_error "install_helix_grammars: custom grammars failed to build: ${not_built[*]}"
		return 1
	fi
	gum_success "Helix custom grammars built (${custom[*]})."
}

install_glow() {
	install_github_release charmbracelet/glow glow '.'
}

install_mdterm() {
	# Prebuilt binary from bahdotsh/mdterm releases (musl tarball preferred).
	install_github_release bahdotsh/mdterm mdterm 'mdterm-'
}

install_lazygit() {
	install_github_release jesseduffield/lazygit lazygit '.'
}

install_lazydocker() {
	install_github_release jesseduffield/lazydocker lazydocker '.'
}

install_lazysql() {
	install_github_release jorgerojas26/lazysql lazysql '.'
}

install_btop() {
	if [[ "$OS_TYPE" == "linux" ]]; then
		if command_exists snap; then
			sudo snap install btop
		else
			apt_install btop
		fi
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install btop
	fi
	gum_success "btop installed successfully."
}

install_htop() {
	# Ubuntu 24.04 ships htop 3.3.0 in the archive, so a plain apt install is a
	# few seconds instead of the multi-minute autotools build-from-source that
	# used to dominate fresh Linux installs. Trade-off: apt's 3.3.0 rather than
	# the latest git HEAD — acceptable for an interactive process viewer.
	if [[ "$OS_TYPE" == "mac" ]]; then
		brew install htop
	else
		apt_install htop
	fi
	gum_success "htop installed successfully."
}

install_ctop() {
	sudo mkdir -p /usr/local/bin
	local arch
	arch="$(uname -m)"
	if [[ "$OS_TYPE" == "linux" ]]; then
		local ctop_arch="amd64"
		[[ "$arch" == "aarch64" ]] && ctop_arch="arm64"
		sudo curl -Lo /usr/local/bin/ctop "https://github.com/bcicen/ctop/releases/download/v0.7.7/ctop-0.7.7-linux-${ctop_arch}"
	elif [[ "$OS_TYPE" == "mac" ]]; then
		local ctop_arch="amd64"
		[[ "$arch" == "arm64" ]] && ctop_arch="arm64"
		sudo curl -Lo /usr/local/bin/ctop "https://github.com/bcicen/ctop/releases/download/v0.7.7/ctop-0.7.7-darwin-${ctop_arch}"
	fi
	sudo chmod +x /usr/local/bin/ctop
	gum_success "ctop installed successfully."
}

install_bfs() {
	install_on_brew_or_mac "bfs" "tavianator/tap/bfs"
}

install_shellcheck() {
	install_on_brew_or_mac "shellcheck"
}

# Test framework for the shell tools in tools/ (see tools/tests/*.bats).
install_bats() {
	install_on_brew_or_mac "bats" "bats-core"
}

install_claude_code_cli() {
	# Install via npm
	run_remote_installer https://claude.ai/install.sh
}

install_chafa() {
	if [[ "$OS_TYPE" == "linux" ]]; then
		apt_install chafa
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install chafa
	fi
}

install_gum() {
	if [[ "$OS_TYPE" == "linux" ]]; then
		# charm apt repo is registered by ensure_apt_repos
		apt_install gum
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install gum
	fi
}

install_yq() {
	if [[ "$OS_TYPE" == "linux" ]]; then
		if command_exists snap; then
			sudo snap install yq
		else
			local arch
			arch="$(uname -m)"
			local yq_arch="amd64"
			[[ "$arch" == "aarch64" ]] && yq_arch="arm64"
			sudo curl -Lo /usr/local/bin/yq "https://github.com/mikefarah/yq/releases/latest/download/yq_linux_${yq_arch}"
			sudo chmod +x /usr/local/bin/yq
		fi
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install yq
	fi
}

install_csvcut() {
	install_on_brew_or_mac "csvkit"
	gum_success "csvkit installed successfully; csvcut is now available."
}

install_xclip() {
	[[ "$OS_TYPE" == "mac" ]] && return 0
	apt_install xclip
	gum_warning "NOTE: For remote tmux clipboard functionality, ensure X11 forwarding is enabled in your SSH config:"
	gum_warning "  Add 'ForwardX11 yes' to your ~/.ssh/config for the relevant hosts"
}

install_xsel() {
	[[ "$OS_TYPE" == "mac" ]] && return 0
	apt_install xsel
}

# Image support (sixel, kitty graphics) in tmux needs 3.9+, which is ahead of
# every packaged release, so tmux is built from the latest source with
# --enable-images. It must also link libpng: without it tmux rejects PNG images
# (Homebrew's --HEAD formula leaves libpng out, so it is not used).
TMUX_MIN_VERSION="3.9"

# "tmux 3.7c" -> 3.7, "tmux next-3.9" -> 3.9; empty when tmux is absent.
tmux_version() {
	command_exists tmux || return 0
	tmux -V | sed -E 's/^tmux (next-)?([0-9]+\.[0-9]+).*/\2/'
}

# True when the tmux on PATH links libpng.
tmux_has_libpng() {
	local bin
	bin="$(command -v tmux)" || return 1
	if [[ "$OS_TYPE" == "mac" ]]; then
		otool -L "$bin" | grep -q libpng
	else
		ldd "$bin" | grep -q libpng
	fi
}

tmux_is_current() {
	local have
	have="$(tmux_version)"
	[[ -n "$have" ]] && [[ "$(printf '%s\n%s\n' "$TMUX_MIN_VERSION" "$have" | sort -V | head -n1)" == "$TMUX_MIN_VERSION" ]] && tmux_has_libpng
}

build_tmux_from_source_linux() {
	apt_install build-essential autoconf automake pkg-config bison libevent-dev libncurses-dev libutf8proc-dev libpng-dev zlib1g-dev git
	local src
	src="$(mktemp -d)"
	git clone --depth 1 https://github.com/tmux/tmux.git "$src/tmux"
	(
		cd "$src/tmux" &&
			sh autogen.sh &&
			./configure --prefix=/usr/local --enable-images --enable-utf8proc &&
			make -j"$(nproc)" &&
			sudo make install
	)
	rm -rf "$src"
	# Drop the packaged tmux so an old /usr/bin/tmux can never shadow the build.
	if dpkg -s tmux >/dev/null 2>&1; then
		sudo env DEBIAN_FRONTEND=noninteractive apt-get remove -y tmux
	fi
	hash -r
}

# Builds into ~/.local (ahead of /opt/homebrew/bin on PATH). Build deps are
# installed explicitly so Homebrew never autoremoves them as orphans.
build_tmux_from_source_mac() {
	local deps=(libevent ncurses utf8proc libpng jemalloc pkgconf autoconf automake m4)
	brew install "${deps[@]}"
	# A brew tmux would be a second, image-less copy; --ignore-dependencies
	# alone still autoremoves its deps, so they were pinned as installed above.
	if brew list --versions tmux >/dev/null 2>&1; then
		brew uninstall --ignore-dependencies tmux
	fi
	local src pc
	src="$(mktemp -d)"
	# shellcheck disable=SC2046 # one prefix per word
	pc="$(printf '%s/lib/pkgconfig:' $(brew --prefix libpng ncurses libevent utf8proc))"
	git clone --depth 1 https://github.com/tmux/tmux.git "$src/tmux"
	(
		cd "$src/tmux" &&
			sh autogen.sh &&
			PKG_CONFIG_PATH="$pc" ./configure --prefix="$HOME/.local" --enable-images --enable-utf8proc &&
			make -j"$(sysctl -n hw.ncpu)" &&
			make install
	)
	rm -rf "$src"
	hash -r
}

# Idempotent: does nothing when tmux is already >= TMUX_MIN_VERSION.
install_tmux() {
	if tmux_is_current; then
		gum_dim "tmux $(tmux_version) is current (>= $TMUX_MIN_VERSION)."
		return 0
	fi
	gum_info "tmux '$(tmux_version)' is older than $TMUX_MIN_VERSION; building latest tmux from source..."
	if [[ "$OS_TYPE" == "linux" ]]; then
		build_tmux_from_source_linux
	elif [[ "$OS_TYPE" == "mac" ]]; then
		build_tmux_from_source_mac
	fi
	if ! tmux_is_current; then
		gum_error "install_tmux: expected tmux >= $TMUX_MIN_VERSION after install, got '$(tmux -V 2>&1)' at '$(command -v tmux)'"
		return 1
	fi
	gum_success "tmux $(tmux_version) installed. Run 'tmux kill-server' in every tmux layer so the new version takes over."
}

# Eternal Terminal: client (et) and server (etserver, port 2022). The server
# runs as root so it can log in as any user, hence the sudo service start.
install_et() {
	if [[ "$OS_TYPE" == "mac" ]]; then
		brew install et
		sudo brew services start et
	else
		sudo add-apt-repository -y ppa:jgmath2000/et
		sudo apt-get update
		apt_install et
		sudo systemctl enable --now et
	fi
}

install_rg() {
	if [[ "$OS_TYPE" == "linux" ]]; then
		apt_install ripgrep
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install ripgrep
	fi
	gum_success "rg installed successfully."
}

install_fd() {
	if [[ "$OS_TYPE" == "linux" ]]; then
		apt_install fd-find
		# fd-find installs as fdfind on Debian/Ubuntu; symlink to fd
		ln -sf "$(command -v fdfind)" "$HOME/bin/fd"
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install fd
	fi
	gum_success "fd installed successfully."
}

install_jq() {
	if [[ "$OS_TYPE" == "linux" ]]; then
		apt_install jq
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install jq
	fi
	gum_success "jq installed successfully."
}

install_pq() {
	local url="https://raw.githubusercontent.com/kouta-kun/pq/main/bin/pq"
	local dest="$HOME/bin/pq"
	curl -fsSL "$url" -o "$dest" && chmod +x "$dest" || {
		gum_error "pq download failed from $url"
		return 1
	}
	gum_success "pq installed successfully."
}

install_bat() {
	# Prebuilt binary from sharkdp/bat releases (musl tarball preferred on Linux).
	# Replaces the old pinned-0.18.3 tarball download.
	install_github_release sharkdp/bat bat 'bat-v'
	gum_success "bat installed successfully."
}

install_eza() {
	if [[ "$OS_TYPE" == "mac" ]]; then
		brew install eza
	else
		# unpinned latest release; prefers the musl tarball for portability
		install_github_release eza-community/eza eza 'unknown-linux'
	fi
	gum_success "eza installed successfully."
}

install_duckdb() {
	if [[ "$OS_TYPE" == "mac" ]]; then
		brew install duckdb
	else
		install_github_release duckdb/duckdb duckdb 'duckdb_cli'
	fi
	# sqlite reader for table-preview on .db files (otherwise fetched on first use)
	duckdb -c "INSTALL sqlite"
	gum_success "duckdb installed successfully."
}

install_fzf_tab_completion() {
	git_clone_atomic https://github.com/lincheney/fzf-tab-completion "$HOME/.zprezto/contrib/fzf-tab-completion"
	gum_success "fzf-tab-completion installed successfully."

	if [[ "$OS_TYPE" == "mac" ]]; then
		brew install gawk grep gnu-sed coreutils
	fi
}

install_ml_helpers() {
	gum_warning "WARNING!!!"
	gum_warning "REPLACE THIS WITH UV"
	git clone https://github.com/vmasrani/machine_learning_helpers.git "$HOME/.python"
	gum_warning "machine_learning_helpers installed successfully."
}

install_hypers() {
	gum_warning "WARNING!!!"
	gum_warning "REPLACE THIS WITH UV"
	git clone https://github.com/vmasrani/hypers.git "$HOME/hypers"
	gum_warning "hypers installed successfully."
}

install_tpm() {
	git_clone_atomic https://github.com/tmux-plugins/tpm "$HOME/.tmux/plugins/tpm"
	gum_success "tmux plugin manager installed successfully."
}

# tmux-powerkit (the tmux theme) requires bash 5+; macOS ships 3.2. Install
# Homebrew bash on mac and fail loudly if the resulting bash is still too old.
install_modern_bash() {
	local bash_bin="bash"
	if [[ "$OS_TYPE" == "mac" ]]; then
		[[ -x /opt/homebrew/bin/bash ]] || brew install bash
		bash_bin=/opt/homebrew/bin/bash
	fi
	local major
	major=$("$bash_bin" -c 'echo "${BASH_VERSINFO[0]}"')
	if ((major < 5)); then
		gum_error "install_modern_bash: $bash_bin is bash $major; tmux-powerkit needs bash 5+ (brew install bash / apt install bash)"
		return 1
	fi
	gum_success "bash $major available for tmux-powerkit."
}

# Install every tmux plugin declared in ~/.tmux.conf via tpm, then VERIFY each
# one landed as a git checkout. The old inline `install_plugins >/dev/null ||
# warn` swallowed failures, so a transient clone error (or a headless tmux
# hiccup) left plugins missing while setup still reported success. This makes
# the step loud, retried once, verified, and a no-op on re-runs.
install_tmux_plugins() {
	local tpm_dir="$HOME/.tmux/plugins/tpm"
	if [[ ! -x "$tpm_dir/bin/install_plugins" ]]; then
		gum_error "install_tmux_plugins: tpm not found at $tpm_dir (run install_tpm first)"
		return 1
	fi
	if ! command_exists tmux; then
		gum_error "install_tmux_plugins: tmux is not on PATH; install tmux first"
		return 1
	fi

	local conf="$HOME/.tmux.conf"
	# tpm installs into $TMUX_PLUGIN_MANAGER_PATH, defaulting to ~/.tmux/plugins.
	local plugins_root="${TMUX_PLUGIN_MANAGER_PATH:-$HOME/.tmux/plugins}"

	# Declared plugins: `set -g @plugin 'owner/name'`, reduced to <name>, minus tpm.
	local -a plugins=()
	local owner_name name
	while IFS= read -r owner_name; do
		name="${owner_name##*/}"
		[[ -z "$name" || "$name" == "tpm" ]] && continue
		plugins+=("$name")
	done < <(grep -oE "^[[:space:]]*set -g @plugin '[^']+'" "$conf" 2>/dev/null | sed -E "s/.*'([^']+)'.*/\1/")

	if [[ ${#plugins[@]} -eq 0 ]]; then
		gum_warning "install_tmux_plugins: no @plugin entries found in $conf; nothing to do."
		return 0
	fi

	# Guard: if every declared plugin is already a git checkout, do nothing.
	local -a missing=()
	local p
	for p in "${plugins[@]}"; do
		[[ -d "$plugins_root/$p/.git" ]] || missing+=("$p")
	done
	if [[ ${#missing[@]} -eq 0 ]]; then
		gum_dim "tmux plugins already installed (${#plugins[@]} plugins)."
		return 0
	fi

	gum_info "Installing tmux plugins: ${missing[*]}"
	# tpm reads ~/.tmux.conf via `tmux start-server`; keep output visible. Retry
	# once so a single transient git clone failure doesn't strand a plugin.
	"$tpm_dir/bin/install_plugins" || {
		gum_warning "tpm install_plugins failed once; retrying..."
		"$tpm_dir/bin/install_plugins" || true
	}
	"$tpm_dir/bin/clean_plugins" || gum_warning "tpm clean_plugins reported an error (ignored)"

	# Verify: every declared plugin must now be a git checkout, else fail loud.
	missing=()
	for p in "${plugins[@]}"; do
		[[ -d "$plugins_root/$p/.git" ]] || missing+=("$p")
	done
	if [[ ${#missing[@]} -gt 0 ]]; then
		gum_error "tmux plugins failed to install: ${missing[*]} (expected git checkouts under $plugins_root)"
		return 1
	fi
	gum_success "tmux plugins installed and verified (${#plugins[@]} plugins)."
}

install_git_fuzzy() {
	git_clone_atomic https://github.com/bigH/git-fuzzy.git "$HOME/bin/_git-fuzzy"
	ln -sf "$HOME/bin/_git-fuzzy/bin/git-fuzzy" "$HOME/bin/git-fuzzy"
	gum_success "git-fuzzy setup completed."
}

install_diff_so_fancy() {
	git_clone_atomic https://github.com/so-fancy/diff-so-fancy.git "$HOME/bin/_diff-so-fancy"
	ln -sf "$HOME/bin/_diff-so-fancy/diff-so-fancy" "$HOME/bin/diff-so-fancy"
	git config --global core.pager "diff-so-fancy | less --tabs=4 -RF"
	git config --global interactive.diffFilter "diff-so-fancy --patch"
	gum_success "diff-so-fancy setup completed."
}

install_zprezto() {
	git_clone_atomic https://github.com/sorin-ionescu/prezto.git "$HOME/.zprezto" --recursive
	gum_success "zprezto installed successfully."
}

install_meslo_font() {
	local font_installed=false
	if [[ "$OS_TYPE" == "mac" ]]; then
		(brew list --cask font-meslo-lg-nerd-font) &>/dev/null && font_installed=true
		(ls ~/Library/Fonts/MesloLGSNerdFontMono*.ttf /Library/Fonts/MesloLGSNerdFontMono*.ttf) &>/dev/null && font_installed=true
	elif command_exists fc-list; then
		fc-list -q "MesloLGS Nerd Font Mono" && font_installed=true
	fi

	if [[ "$font_installed" == "false" ]]; then
		gum_info "Installing MesloLGS Nerd Font Mono..."
		if [[ "$OS_TYPE" == "mac" ]]; then
			brew install --cask font-meslo-lg-nerd-font
		else
			apt_install fontconfig
			# Direct download method for Linux
			mkdir -p "$HOME/.local/share/fonts"
			curl -fL "https://raw.githubusercontent.com/ryanoasis/nerd-fonts/v3.5.1/patched-fonts/Meslo/S/MesloLGSNerdFontMono-Regular.ttf" \
				--output "$HOME/.local/share/fonts/MesloLGSNerdFontMono-Regular.ttf"
			curl -fL "https://raw.githubusercontent.com/ryanoasis/nerd-fonts/v3.5.1/patched-fonts/Meslo/S/MesloLGSNerdFontMono-Bold.ttf" \
				--output "$HOME/.local/share/fonts/MesloLGSNerdFontMono-Bold.ttf"
			curl -fL "https://raw.githubusercontent.com/ryanoasis/nerd-fonts/v3.5.1/patched-fonts/Meslo/S/MesloLGSNerdFontMono-Italic.ttf" \
				--output "$HOME/.local/share/fonts/MesloLGSNerdFontMono-Italic.ttf"
			curl -fL "https://raw.githubusercontent.com/ryanoasis/nerd-fonts/v3.5.1/patched-fonts/Meslo/S/MesloLGSNerdFontMono-BoldItalic.ttf" \
				--output "$HOME/.local/share/fonts/MesloLGSNerdFontMono-BoldItalic.ttf"
			fc-cache -f -v
		fi
		gum_success "MesloLGS Nerd Font Mono installed successfully."
	else
		gum_dim "MesloLGS Nerd Font Mono is already installed."
	fi
}

install_p10k_fonts() {
	local font_dir="$HOME/Library/Fonts"
	[[ "$OS_TYPE" == "mac" ]] || font_dir="$HOME/.local/share/fonts"
	mkdir -p "$font_dir"

	local base="https://github.com/romkatv/powerlevel10k-media/raw/master"
	local style installed=false
	for style in "Regular" "Bold" "Italic" "Bold Italic"; do
		local file="MesloLGS NF $style.ttf"
		if [[ -f "$font_dir/$file" ]]; then
			continue
		fi
		gum_info "Downloading $file..."
		curl -fL "$base/${file// /%20}" --output "$font_dir/$file"
		installed=true
	done

	if [[ "$installed" == "true" ]]; then
		[[ "$OS_TYPE" == "mac" ]] || { apt_install fontconfig; fc-cache -f; }
		gum_success "MesloLGS NF (Powerlevel10k) fonts installed."
	else
		gum_dim "MesloLGS NF (Powerlevel10k) fonts are already installed."
	fi
}

install_ghostty() {
	if [[ -n "$SSH_CONNECTION" ]]; then
		gum_dim "Skipping Ghostty (running over SSH; only the local machine needs it)."
	elif [[ "$OS_TYPE" == "mac" ]]; then
		if [ ! -d "/Applications/Ghostty.app" ]; then
			gum_info "Installing Ghostty..."
			brew install --cask ghostty
			gum_success "Ghostty installed successfully."
		else
			gum_dim "Ghostty is already installed."
		fi
	else
		gum_warning "Ghostty install is only automated on macOS."
	fi
}

install_iterm2() {
	if [[ "$OS_TYPE" == "mac" ]]; then
		if [ ! -d "/Applications/iTerm.app" ]; then
			gum_info "Installing iTerm2..."
			brew install --cask iterm2
			gum_success "iTerm2 installed successfully."
		else
			gum_dim "iTerm2 is already installed."
		fi

	else
		gum_warning "iTerm2 is only available on macOS."
	fi
}

install_nvm() {
	# Resumable: ~/.nvm exists the instant the nvm installer starts, but node
	# only arrives after `nvm install --lts`. A run killed in between must, on
	# resume, still finish installing node (never skip it because the dir is
	# there). Called unconditionally from setup.sh; every step below is guarded
	# so a completed run is a quiet no-op.
	export NVM_DIR="$HOME/.nvm"
	if [ ! -s "$NVM_DIR/nvm.sh" ]; then
		gum_info "Installing NVM..."
		curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh | bash
	fi
	# shellcheck disable=SC1091
	[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
	# NOTE: do NOT source $NVM_DIR/bash_completion here. setup.sh runs under a
	# non-interactive zsh, where nvm's bash completion triggers `compinit` and
	# aborts with "not interactive and can't open terminal". It is only needed for
	# interactive completion (loaded from shell/.paths.zsh), never to install node.

	# Key on nvm's OWN node, never on a system node that may already be on PATH
	# (e.g. the macOS CI runner ships one). Otherwise npm -g installs would land
	# in a system prefix we may not own. Install LTS only if nvm has no node yet.
	local nvm_node
	nvm_node="$(find "$NVM_DIR/versions/node" -maxdepth 3 -type f -name node 2>/dev/null | head -1)"
	if [ -z "$nvm_node" ]; then
		gum_info "Installing latest LTS Node.js via nvm..."
		nvm install --lts
	fi
	# Select nvm's node for the rest of this run so npm/npx resolve to it.
	nvm use --lts >/dev/null 2>&1 || nvm use default >/dev/null 2>&1 || true

	if ! command_exists node; then
		gum_error "install_nvm: node is still unavailable after nvm install --lts"
		return 1
	fi
	gum_success "NVM ready with Node $(node --version)."
}

install_unzip() {
	gum_info "Installing unzip..."
	install_on_brew_or_mac unzip unzip
	gum_success "unzip installed successfully."
}

install_bun() {
	gum_info "Installing Bun..."
	if [[ "$OS_TYPE" == "mac" ]]; then
		brew tap oven-sh/bun
		brew install bun
	else
		run_remote_installer https://bun.sh/install
		export PATH="$HOME/.bun/bin:$PATH"
	fi
	gum_success "Bun installed successfully."
}

install_pm2() {
	gum_info "Installing PM2..."
	npm install pm2 -g
	gum_success "PM2 installed successfully."
}

install_yarn() {
	gum_info "Installing Yarn..."
	npm install --global yarn
	gum_success "Yarn installed successfully."
}

install_bash_language_server() {
	gum_info "Installing bash-language-server..."
	npm i -g bash-language-server
}

install_yaml_language_server() {
	gum_info "Installing yaml-language-server..."
	npm i -g yaml-language-server
}

install_vscode_langservers_extracted() {
	gum_info "Installing vscode-langservers-extracted..."
	npm i -g vscode-langservers-extracted
}

install_rich_cli() {
	uv tool install rich-cli
	gum_success "rich-cli installed successfully."
}

install_markitdown() {
	uv tool install --python 3.13 "markitdown[all]"
	gum_success "markitdown installed successfully."
}

install_visidata() {
	uv tool install --python 3.13 --with lxml --with pdfminer.six visidata
	gum_success "visidata installed successfully."
}

install_ty() {
	uv tool install ty@latest
}

install_markdown_oxide() {
	install_github_release Feel-ix-343/markdown-oxide markdown-oxide '.'
}

install_simple_completion_language_server() {
	# No prebuilt binaries published (estin/simple-completion-language-server has
	# no GitHub releases and no crates.io publish), so build from git source.
	# This is intentionally the ONLY compile-from-source step left in setup.sh;
	# every other tool now downloads a prebuilt binary.
	source "$HOME/.cargo/env" 2>/dev/null || true
	export PATH="$HOME/.cargo/bin:$PATH"
	cargo install --git https://github.com/estin/simple-completion-language-server.git
}

install_taplo_cli() {
	# Prebuilt binary from tamasfe/taplo releases. Assets are bare gzipped
	# binaries named taplo-<os>-<arch>.gz (the -full- LSP build is not published
	# as a release asset, so no exclusion is needed here).
	install_github_release tamasfe/taplo taplo 'taplo-'
}

install_uwu() {
	gum_info "Installing uwu..."
	local temp_dir="/tmp/uwu_build_$$"

	# Clone and build in temp directory (subshell preserves working directory)
	git_clone_atomic https://github.com/context-labs/uwu.git "$temp_dir"
	(
		cd "$temp_dir"

		# Check if bun is installed
		if ! command_exists "bun"; then
			gum_info "Bun is required for uwu. Installing bun first..."
			install_bun
		fi

		# Install dependencies and build
		bun install
		bun run build

		# Make binary executable and move to PATH
		chmod +x dist/uwu-cli
		sudo mv dist/uwu-cli /usr/local/bin/uwu-cli
	)

	# Clean up temp directory
	rm -rf "$temp_dir"

	gum_success "uwu installed successfully."
}

install_codex() {
	gum_info "Installing OpenAI Codex CLI..."
	npm install -g @openai/codex
	if ! codex --version >/dev/null 2>&1; then
		gum_error "Codex installed, but its platform binary cannot run. Reinstall Node/npm and retry."
		return 1
	fi
	gum_success "Codex installed successfully."
}

ensure_codex() {
	if command_exists codex && codex --version >/dev/null 2>&1; then
		gum_dim "codex is already installed."
		return 0
	fi

	if command_exists codex; then
		gum_warning "Codex wrapper exists but cannot run; reinstalling it..."
	fi
	install_codex
}

install_opencode() {
	gum_info "Installing OpenCode AI coding TUI..."
	run_remote_installer https://opencode.ai/install
	gum_success "OpenCode installed successfully."
}

# ===================================================================
# Linter installations (for universal lint tool)
# ===================================================================

install_ruff() {
	uv tool install ruff
}

install_sourcery() {
	uv tool install sourcery
}

install_biome() {
	if [[ "$OS_TYPE" == "mac" ]]; then
		brew install biome
	else
		npm install -g @biomejs/biome
	fi
}

install_shfmt() {
	if [[ "$OS_TYPE" == "linux" ]]; then
		local version
		version=$(curl -s https://api.github.com/repos/mvdan/sh/releases/latest | grep '"tag_name"' | cut -d'"' -f4)
		curl -sLo /tmp/shfmt "https://github.com/mvdan/sh/releases/download/${version}/shfmt_${version}_linux_amd64"
		chmod +x /tmp/shfmt
		sudo mv /tmp/shfmt /usr/local/bin/shfmt
	elif [[ "$OS_TYPE" == "mac" ]]; then
		brew install shfmt
	fi
}

install_just() {
	# Prebuilt binary from casey/just releases (musl tarball preferred).
	install_github_release casey/just just 'just-'
	gum_success "just installed successfully."
}

install_gh() {
	if [[ "$OS_TYPE" == "mac" ]]; then
		brew install gh
	else
		# GitHub CLI apt repo is registered by ensure_apt_repos
		apt_install gh
	fi
	gum_success "gh installed successfully."
}

install_yamllint() {
	uv tool install yamllint
}

install_hadolint() {
	if [[ "$OS_TYPE" == "mac" ]]; then
		brew install hadolint
	else
		# Download binary for Linux
		local hadolint_url="https://github.com/hadolint/hadolint/releases/latest/download/hadolint-Linux-x86_64"
		sudo curl -L "$hadolint_url" -o /usr/local/bin/hadolint
		sudo chmod +x /usr/local/bin/hadolint
	fi
}

install_golangci_lint() {
	if [[ "$OS_TYPE" == "mac" ]]; then
		brew install golangci-lint
	else
		# Official install script fetches a prebuilt binary (no go-build from source)
		run_remote_installer https://raw.githubusercontent.com/golangci/golangci-lint/HEAD/install.sh -b "$HOME/.local/bin"
	fi
}
