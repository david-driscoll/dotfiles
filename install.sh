#!/usr/bin/env bash
# install.sh — non-interactive, idempotent, mise-first bootstrap for Linux.
#
# This is the GitHub Codespaces convention (Codespaces runs it automatically
# on container creation) and is also used directly by self-hosted Coder
# workspaces and WSL. Both Codespaces and Coder are ephemeral Linux boxes
# with no attached TTY — anything that prompts here will hang the container
# build, so every step in this script must either be silent-safe or degrade
# to a logged warning instead of blocking on input.
#
# Flow: install mise (if absent) -> symlink ~/dotfiles at this checkout ->
# link this repo's mise config files into ~/.config/mise -> in a Coder
# workspace, select the config.coder.toml layer and move the workspace's own
# ~/.gitconfig out of [dotfiles]' way -> `mise trust` the configs by
# explicit path -> `mise bootstrap --yes`, which
# is the single declarative step that installs OS packages, applies
# [dotfiles], and installs [tools]. See #61 (epic) and #68 for the full
# rationale, and PRs #79/#81 for how [dotfiles]/[bootstrap.packages] got
# populated.
#
# macOS is NOT this script's job — see check_os() below.

set -euo pipefail

log() {
	printf '[install.sh] %s\n' "$*"
}

die() {
	printf '[install.sh] ERROR: %s\n' "$*" >&2
	exit 1
}

# Resolve the repo root from this script's own location rather than
# assuming ~/dotfiles — Codespaces clones to /workspaces/<repo>, Coder
# workspaces vary, and WSL invocations (setup/setup-wsl.ps1) run this via
# a /mnt/c/... path.
resolve_repo_dir() {
	local script_path="${BASH_SOURCE[0]}"
	(cd -- "$(dirname -- "$script_path")" >/dev/null 2>&1 && pwd -P)
}

REPO_DIR="$(resolve_repo_dir)"
readonly REPO_DIR

require_cmd() {
	command -v "$1" >/dev/null 2>&1 || die "required command '$1' not found on PATH"
}

# --- OS guard ---------------------------------------------------------
#
# This script's job is Linux (Codespaces/Coder/WSL — WSL reports as plain
# "linux" via uname, same as mise sees it, so no special-casing is needed
# or possible here). macOS gets its own entry point per #69
# (setup/setup-macos.sh), which does not exist yet as of this rewrite —
# handle that gracefully instead of exec-ing a missing file and dying with
# a confusing "No such file or directory".
check_os() {
	local os
	os="$(uname -s)"
	if [ "$os" != "Linux" ]; then
		if [ "$os" = "Darwin" ]; then
			if [ -x "$REPO_DIR/setup/setup-macos.sh" ]; then
				log "macOS detected — delegating to setup/setup-macos.sh"
				exec "$REPO_DIR/setup/setup-macos.sh"
			fi
			die "macOS detected, but this script only bootstraps Linux (Codespaces/Coder/WSL). setup/setup-macos.sh (#69) doesn't exist yet — for now, run setup/setup-osx.sh instead, or wait for #69."
		fi
		die "unsupported OS '$os' — this script only bootstraps Linux (Codespaces/Coder/WSL)."
	fi
	log "OS: Linux ($(uname -m))"
}

# --- mise install -------------------------------------------------------
#
# Idempotent: skips entirely if mise is already resolvable, either on PATH
# or at its default install location. mise's own installer
# (https://mise.run) is itself safe to re-run — it just re-downloads and
# overwrites the binary — but this skips the network round trip entirely
# when it's not needed.
install_mise() {
	if command -v mise >/dev/null 2>&1; then
		log "mise already on PATH ($(command -v mise)) — skipping install"
		return 0
	fi
	if [ -x "$HOME/.local/bin/mise" ]; then
		log "mise already installed at ~/.local/bin/mise — skipping install"
		return 0
	fi

	require_cmd curl

	log "installing mise via https://mise.run"
	local installer
	installer="$(mktemp)"

	# Download first rather than piping straight into sh: this lets us
	# confirm the download actually completed (curl's own exit code) and
	# sanity-check the content before executing anything, instead of
	# streaming an in-progress (and on a flaky network, possibly
	# truncated) response directly into a shell. mise's installer already
	# validates its own downloaded *tarball* against a baked-in checksum
	# internally — this extra step only covers the installer script
	# itself, which that internal check doesn't cover.
	#
	# mise's docs (https://mise.jdx.dev/installing-mise.html) document a
	# stronger option for confirming the installer hasn't been tampered
	# with: fetch it alongside a detached GPG signature
	# (https://mise.jdx.dev/install.sh.sig) and verify against mise's
	# release key before running it. That's not wired up here because it
	# needs a reachable keyserver, which is one more thing that can hang
	# or fail in a locked-down ephemeral container — if that's wanted,
	# swap the curl call below for the documented gpg --recv-keys /
	# gpg --decrypt sequence.
	if ! curl -fsSL https://mise.run -o "$installer"; then
		rm -f "$installer"
		die "failed to download the mise installer from https://mise.run"
	fi
	# Read the first line directly rather than `head -n1 | grep -q`: under
	# pipefail, grep -q exiting early can SIGPIPE head and fail the check
	# on a good file (SC2337). `|| true` covers a file with no newline.
	local installer_first_line=''
	if [ -s "$installer" ]; then
		IFS= read -r installer_first_line <"$installer" || true
	fi
	if [[ "$installer_first_line" != '#!'* ]]; then
		rm -f "$installer"
		die "mise installer download looks corrupt (empty or missing shebang) — refusing to execute it"
	fi

	if ! sh "$installer"; then
		rm -f "$installer"
		die "mise installer exited non-zero"
	fi
	rm -f "$installer"

	[ -x "$HOME/.local/bin/mise" ] || die "mise installer completed but ~/.local/bin/mise is not present — something changed upstream"
	log "mise installed to ~/.local/bin/mise"
}

# --- ~/dotfiles symlink ---------------------------------------------------
#
# Everything downstream addresses this repo as ~/dotfiles: every [dotfiles]
# source and `dotfiles.root` in .config/mise/config*.toml, STARSHIP_CONFIG
# and COPILOT_CUSTOM_INSTRUCTIONS_DIRS in .bashrc/.zshrc. Only a hand-made
# clone actually lands there -- Coder's dotfiles module clones to
# ~/.config/coderv2/dotfiles and Codespaces to /workspaces/.codespaces/...,
# where `mise bootstrap` fails with "sources do not exist" for all 16
# entries. Point ~/dotfiles at the real checkout instead of teaching every
# consumer a second path.
link_repo_home() {
	local target="$HOME/dotfiles"

	if [ "$REPO_DIR" = "$target" ]; then
		return 0
	fi
	if [ -L "$target" ]; then
		if [ "$(readlink "$target")" = "$REPO_DIR" ]; then
			# shellcheck disable=SC2088 # literal ~ in a message, not a path
			log "~/dotfiles already links to $REPO_DIR"
			return 0
		fi
		# shellcheck disable=SC2088 # literal ~ in a message, not a path
		log "~/dotfiles is a symlink to '$(readlink "$target")' — relinking to $REPO_DIR"
		rm -f "$target"
	elif [ -e "$target" ]; then
		# A real second checkout. Leave it alone: [dotfiles] will resolve
		# against IT, which is at least self-consistent, and deleting or
		# moving a git checkout from a bootstrap script is not.
		log "WARNING: ~/dotfiles already exists and is not this checkout ($REPO_DIR) — [dotfiles] sources will resolve against it"
		return 0
	fi

	ln -s "$REPO_DIR" "$target"
	log "linked ~/dotfiles -> $REPO_DIR"
}

# --- ~/.config/mise config links ------------------------------------------
#
# The bootstrap links that can't be left to [dotfiles]: config.toml is the
# file [dotfiles] itself lives in, so mise can't declare it before it can
# read it (chicken-and-egg), and config.<os>.toml is not a [dotfiles] entry
# at all.
#
# ~/.config/mise is a REAL directory holding per-file symlinks -- the same
# shape [dotfiles] itself produces ("~/.config/mise/config.toml" and
# "~/.config/mise/scripts" are both entries). This used to symlink the whole
# directory at the checkout, which made those two entries self-referential:
# the target already existed as the source file seen through the directory
# link, and `mise bootstrap` stopped at "refusing to overwrite existing
# files". Private age keys are never stored inside ~/.config/mise.
#
# Links are spelled via ~/dotfiles (see link_repo_home) so they are
# byte-identical to the [dotfiles] `source` strings and mise treats them as
# already applied.
link_mise_config() {
	local target="$HOME/.config/mise"
	local source="$HOME/dotfiles/.config/mise"

	[ -d "$source" ] || die "expected $source to exist (this repo's mise config) but it doesn't"

	mkdir -p "$HOME/.config"

	if [ -L "$target" ]; then
		# shellcheck disable=SC2088 # literal ~ in a message, not a path
		log "~/.config/mise is a whole-directory symlink to '$(readlink "$target")' (the old layout) — replacing it with a real directory of per-file links"
		rm -f "$target"
	elif [ -e "$target" ] && [ ! -d "$target" ]; then
		# shellcheck disable=SC2088 # literal ~ in a message, not a path
		die "~/.config/mise exists and is neither a directory nor a symlink — refusing to touch it, please move it aside manually"
	fi
	mkdir -p "$target"

	local cfg name link
	# config.toml + this platform's layer + the workspace layer, if one was
	# detected; config.macos*.toml has no business in a Linux home.
	# Secret-backend layers are deployed via ~/.config/mise/conf.d/backends.
	for cfg in "$source/config.toml" "$source/config.linux.toml" "$source/miserc.toml" ${WORKSPACE_ENV:+"$source/config.$WORKSPACE_ENV.toml"}; do
		[ -f "$cfg" ] || continue
		name="$(basename -- "$cfg")"
		link="$target/$name"
		if [ -L "$link" ]; then
			[ "$(readlink "$link")" = "$cfg" ] && continue
			rm -f "$link"
		elif [ -e "$link" ]; then
			local backup
			backup="${link}.bak.$(date +%Y%m%d%H%M%S)"
			log "$link is a real file — moving it aside to $backup rather than overwriting it"
			mv "$link" "$backup"
		fi
		ln -s "$cfg" "$link"
		log "linked $link -> $cfg"
	done

	mkdir -p "$target/conf.d"
}

# --- workspace environment layer -------------------------------------------
#
# Coder and Codespaces are both plain "linux" to mise, so anything that
# differs between them and a bare-metal box can't live in config.linux.toml.
# Each gets its own layer instead: config.<env>.toml, an explicitly selected
# mise environment, which outranks the platform layers. Only
# config.coder.toml exists today -- a Codespace is recognised but, with no
# layer to select, bootstraps exactly as plain Linux does.
#
# Called before link_mise_config, which links the layer's file.
WORKSPACE_ENV=""

detect_workspace_env() {
	local env=""
	# CODER is set by the Coder agent for every process it starts (the
	# dotfiles module's script included); CODESPACES by GitHub.
	if [ "${CODER:-}" = "true" ]; then
		env="coder"
	elif [ "${CODESPACES:-}" = "true" ]; then
		env="codespaces"
	fi
	[ -n "$env" ] || return 0

	if [ ! -f "$REPO_DIR/.config/mise/config.$env.toml" ]; then
		log "$env workspace detected, but there is no config.$env.toml layer — bootstrapping as plain Linux"
		return 0
	fi
	WORKSPACE_ENV="$env"
	log "$env workspace detected — using the config.$env.toml layer"
}

# trust_and_bootstrap exports MISE_ENV for this script's own mise calls, but
# every later `mise` in the workspace has to resolve the same layer or it
# sees config.linux.toml's entries again. miserc.local.toml is mise's
# per-machine place for that selection, read before any config file and by
# every shell. A real file, not a link: it describes this machine, not the
# repo.
select_workspace_env() {
	[ -n "$WORKSPACE_ENV" ] || return 0

	local miserc="$HOME/.config/mise/miserc.local.toml"
	if [ -e "$miserc" ]; then
		grep -q "\"$WORKSPACE_ENV\"" "$miserc" ||
			log "WARNING: $miserc exists and doesn't select '$WORKSPACE_ENV' — leaving it alone; add env = [\"$WORKSPACE_ENV\"] to it, or later mise runs won't load config.$WORKSPACE_ENV.toml"
		return 0
	fi
	printf 'env = ["%s"]\n' "$WORKSPACE_ENV" >"$miserc"
	log "wrote $miserc (env = [\"$WORKSPACE_ENV\"])"
}

# --- ~/.gitconfig: from repo symlink to machine-owned file -----------------
#
# ~/.gitconfig used to be a [dotfiles] symlink to git/gitconfig. It is now an
# untracked file mise seeds once (create_if_missing) with an include of the
# shared config, so `git config --global` never writes into this repo. mise
# counts any existing ~/.gitconfig as applied, so drop the old link first.
unlink_legacy_gitconfig() {
	local gitconfig="$HOME/.gitconfig"
	[ -L "$gitconfig" ] || return 0
	case "$(readlink "$gitconfig")" in
	*/git/gitconfig)
		rm "$gitconfig"
		log "removed the old ~/.gitconfig symlink so mise can seed the machine-owned file"
		;;
	esac
}

# --- workspace-provisioned ~/.gitconfig -----------------------------------
#
# Coder (like Codespaces) writes a real ~/.gitconfig before this script
# runs. "~/.gitconfig" is a create_if_missing [dotfiles] entry, so mise would
# keep that file as-is and the shared config would never be included.
#
# Move it to ~/.gitconfig.workspace instead, which the layer's
# ~/.gitconfig.local (git/gitconfig.<env>) includes last, so whatever the
# workspace set still wins. Not to ~/.gitconfig.local itself: that is a
# [dotfiles] entry, so mise would overwrite it.
#
# Only with a layer selected. Anywhere else nothing includes the moved
# file, and a real ~/.gitconfig is one somebody wrote by hand.
adopt_workspace_gitconfig() {
	local gitconfig="$HOME/.gitconfig"
	local adopted="$HOME/.gitconfig.workspace"

	[ -n "$WORKSPACE_ENV" ] || return 0
	# Absent, nothing to keep.
	if [ -L "$gitconfig" ] || [ ! -f "$gitconfig" ]; then
		return 0
	fi
	# Already mise's seeded file (a re-run): it's ours, keep it in place.
	if grep -qE '^[[:space:]]*path[[:space:]]*=[[:space:]]*~/dotfiles/git/gitconfig[[:space:]]*$' "$gitconfig"; then
		return 0
	fi

	local stamp
	stamp="$(date +%Y%m%d%H%M%S)"
	if grep -qF '.gitconfig.local' "$gitconfig"; then
		# Not the workspace's file but this repo's own, with its link
		# replaced by a copy (`sed -i` does that). Including it from itself
		# is fatal to every git command ("exceeded maximum include depth"),
		# so it gets a plain backup name instead.
		adopted="${gitconfig}.bak.${stamp}"
	elif [ -e "$adopted" ] || [ -L "$adopted" ]; then
		log "$adopted already exists — moving it aside to ${adopted}.bak.${stamp} rather than overwriting it"
		mv "$adopted" "${adopted}.bak.${stamp}"
	fi

	mv "$gitconfig" "$adopted"
	log "moved the workspace's ~/.gitconfig to $adopted so [dotfiles] can seed ~/.gitconfig"
}

# --- oh-my-zsh (only where zsh exists) -------------------------------------
#
# .zshrc sources $ZSH/oh-my-zsh.sh, and nothing in the mise config installs
# the framework (it is a git clone, not a package or a mise tool). Same step
# as setup-macos.sh's install_oh_my_zsh, but skipped on images without zsh,
# and a failure only warns: bash, the shell most workspace images log in
# with, doesn't need it, so a flaky download must not abort the bootstrap.
install_oh_my_zsh() {
	if ! command -v zsh >/dev/null 2>&1; then
		log "zsh not installed — skipping oh-my-zsh"
		return 0
	fi
	if [ -d "$HOME/.oh-my-zsh" ]; then
		log "oh-my-zsh already installed at ~/.oh-my-zsh — skipping"
		return 0
	fi
	if ! command -v curl >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
		log "WARNING: zsh is installed but curl or git is missing — skipping oh-my-zsh; zsh will start without it"
		return 0
	fi

	log "installing oh-my-zsh (.zshrc depends on \$ZSH/oh-my-zsh.sh)"
	local installer
	installer="$(mktemp)"
	# --unattended, RUNZSH=no, CHSH=no: never prompt, never exec a new zsh,
	# never touch the login shell. KEEP_ZSHRC=yes: leave whatever ~/.zshrc
	# exists alone; [dotfiles] owns it.
	if curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh -o "$installer" &&
		RUNZSH=no CHSH=no KEEP_ZSHRC=yes sh "$installer" --unattended &&
		[ -d "$HOME/.oh-my-zsh" ]; then
		log "oh-my-zsh installed to ~/.oh-my-zsh"
	else
		log "WARNING: oh-my-zsh install failed — zsh will start without it; re-run install.sh to retry"
	fi
	rm -f "$installer"
}

# --- zsh as the login shell (Coder only) -----------------------------------
#
# The Coder agent starts terminals and SSH sessions with the user's shell
# from /etc/passwd, so chsh is what changes it there. Not on Codespaces
# (it hardcodes /bin/bash for every terminal, see config.linux.toml) or a
# plain Linux box, where changing someone's login shell isn't this script's
# call. Needs root or passwordless sudo, which Coder images normally give
# the workspace user; without either it only warns, since `chsh` alone would
# prompt for a password and hang a non-interactive run.
set_login_shell_zsh() {
	[ "$WORKSPACE_ENV" = "coder" ] || return 0

	local zsh_path
	zsh_path="$(command -v zsh 2>/dev/null || true)"
	if [ -z "$zsh_path" ]; then
		log "zsh not installed — keeping the current login shell"
		return 0
	fi

	local user current
	user="$(id -un)"
	current="$(getent passwd "$user" | cut -d: -f7)"
	if [ "$current" = "$zsh_path" ]; then
		log "login shell is already $zsh_path"
		return 0
	fi

	local -a as_root=()
	if [ "$(id -u)" -ne 0 ]; then
		if ! command -v sudo >/dev/null 2>&1 || ! sudo -n true 2>/dev/null; then
			log "WARNING: can't change the login shell to zsh without root or passwordless sudo — run: chsh -s $zsh_path"
			return 0
		fi
		as_root=(sudo -n)
	fi

	# chsh refuses a shell that isn't listed in /etc/shells.
	if ! grep -qxF "$zsh_path" /etc/shells 2>/dev/null; then
		printf '%s\n' "$zsh_path" | "${as_root[@]}" tee -a /etc/shells >/dev/null ||
			log "WARNING: couldn't add $zsh_path to /etc/shells"
	fi

	if "${as_root[@]}" chsh -s "$zsh_path" "$user" 2>/dev/null ||
		"${as_root[@]}" usermod -s "$zsh_path" "$user" 2>/dev/null; then
		log "login shell for $user changed from ${current:-unknown} to $zsh_path (new terminals pick it up)"
	else
		log "WARNING: couldn't change the login shell to zsh — run: sudo chsh -s $zsh_path $user"
	fi
}

# --- login bash must read ~/.bashrc ----------------------------------------
#
# The prompt (starship), mise activation and completions all live in
# ~/.bashrc, but a login bash -- which is what Coder's terminal and SSH
# sessions start -- reads only the first of ~/.bash_profile, ~/.bash_login
# and ~/.profile. Debian's skeleton ~/.profile sources ~/.bashrc; plenty of
# workspace images ship a ~/.bash_profile that doesn't, or no profile at all,
# and then every terminal opens with the image's bare `user@host:~$` prompt.
# Append a guarded source line to whichever file login bash will read.
ensure_login_bash_reads_bashrc() {
	local profile=""
	local candidate
	for candidate in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
		if [ -e "$candidate" ]; then
			profile="$candidate"
			break
		fi
	done

	# shellcheck disable=SC2016 # the grep matches a literal $HOME in the file
	if [ -z "$profile" ]; then
		profile="$HOME/.bash_profile"
	elif grep -qE '(\.|source)[[:space:]]+("?\$HOME"?|~)/\.bashrc' "$profile"; then
		return 0
	fi

	# Resolve a link (e.g. into some other dotfiles checkout) so the line is
	# appended to the real file instead of replacing the link with a copy.
	if [ -L "$profile" ]; then
		profile="$(readlink -f "$profile")"
	fi

	cat >>"$profile" <<'EOF'

# Added by dotfiles install.sh: login shells read this file instead of
# ~/.bashrc, which holds the prompt, mise and completions.
if [ -n "$BASH_VERSION" ] && [ -f "$HOME/.bashrc" ]; then
	. "$HOME/.bashrc"
fi
EOF
	log "made login bash source ~/.bashrc (appended to $profile)"
}

# --- mise trust + bootstrap ----------------------------------------------
#
# MISE_AUTO_ENV=1 makes mise also load config.linux.toml alongside
# config.toml (mise's platform config-file layering — see that file's
# header comment, and .zshrc/.bashrc which export the same var ahead of
# `mise activate` for the same reason). Exported here too since this
# script's own `mise trust`/`mise bootstrap` calls need to see the
# Linux-only [dotfiles] entries as well as the cross-platform ones.
trust_and_bootstrap() {
	export MISE_AUTO_ENV=1
	# The workspace layer, for this script's own calls (see
	# select_workspace_env for everything after it).
	if [ -n "$WORKSPACE_ENV" ]; then
		export MISE_ENV="$WORKSPACE_ENV"
	fi
	if [ -n "${PERSONA:-}" ]; then
		export PERSONA
		log "persona selected: $PERSONA"
	fi

	# Trust each config by explicit path -- NOT `mise trust --all`. `--all`
	# loops "until nothing under cwd is untrusted", and every file under
	# ~/.config/mise resolves to the trust root `~`. Run from that dir it
	# also sees this repo's own mise.toml one level up (the symlink
	# canonicalises into the checkout), which trusting `~` never satisfies,
	# so it re-trusts `~` forever: a Coder workspace logged 306,321
	# `mise trusted ~` lines in five minutes and never reached bootstrap
	# (mise 2026.9.11). The repo-root mise.toml is the one that actually
	# needs trusting -- it is a project config, and its postinstall hooks
	# are what `mise bootstrap` runs from this checkout.
	log "trusting mise config: $REPO_DIR"
	local cfg
	for cfg in "$REPO_DIR/mise.toml" "$REPO_DIR"/.config/mise/config*.toml "$REPO_DIR"/.config/mise/backends/mise.backend-*.toml; do
		[ -f "$cfg" ] || continue
		mise trust --quiet "$cfg" ||
			die "mise trust failed for $cfg — see output above"
	done

	if [ -n "${PERSONA:-}" ]; then
		mise vars "persona=$PERSONA" || die "could not save persona"
	elif [ "$WORKSPACE_ENV" = "coder" ]; then
		mise vars persona=seraph || die "could not save Coder persona"
	fi

	log "running mise bootstrap --yes --prompt-vars (packages, dotfiles, tools, bootstrap task)"
	local -a clean_locks=()
	remember_clean_lockfiles
	run_bootstrap_with_retry
	restore_clean_lockfiles
}

# mise fills in lockfile entries as it installs, which leaves this checkout
# modified. Coder's dotfiles module runs `git pull --rebase` at the next start,
# which refuses to run on a modified checkout, so a workspace would never see
# another dotfiles commit. Put back the lockfiles that were unmodified before
# bootstrap; one with somebody's own edits is left alone. Coder only: anywhere
# else those updates are worth committing. Both use the caller's `clean_locks`.
remember_clean_lockfiles() {
	[ "$WORKSPACE_ENV" = "coder" ] || return 0
	local lock
	while IFS= read -r lock; do
		if git -C "$REPO_DIR" diff --quiet HEAD -- "$lock" 2>/dev/null; then
			clean_locks+=("$lock")
		fi
	done < <(git -C "$REPO_DIR" ls-files -- 'mise*.lock' '.config/mise/mise*.lock' 2>/dev/null)
}

restore_clean_lockfiles() {
	[ "${#clean_locks[@]}" -gt 0 ] || return 0
	git -C "$REPO_DIR" checkout --quiet HEAD -- "${clean_locks[@]}" ||
		log "WARNING: couldn't restore the mise lockfiles — the next dotfiles pull may be refused"
}

# One retry for `mise bootstrap`. mise installs dotnet@10 and dotnet@11 in
# parallel into the same /usr/share/dotnet with the same cached
# dotnet-install.sh, and the two can race ("Text file busy", "Permission
# denied"). /usr/share/dotnet is container-local, so every container
# restart reinstalls both and can hit it again. A second run finds both
# installed and succeeds. Only bootstrap is retried, never the whole script,
# and the attempt count is bounded (DOTFILES_BOOTSTRAP_ATTEMPTS, default 2).
readonly BOOTSTRAP_RETRY_DELAY_SECONDS=5

run_bootstrap_with_retry() {
	local max_attempts="${DOTFILES_BOOTSTRAP_ATTEMPTS:-2}"
	case "$max_attempts" in
	'' | *[!0-9]* | 0)
		log "ignoring invalid DOTFILES_BOOTSTRAP_ATTEMPTS='$max_attempts' — using 2"
		max_attempts=2
		;;
	esac

	local attempt=1
	while :; do
		if mise bootstrap --yes --prompt-vars --force-dotfiles; then
			if [ "$attempt" -gt 1 ]; then
				log "mise bootstrap succeeded on retry (attempt $attempt/$max_attempts)"
			fi
			return 0
		fi
		if [ "$attempt" -ge "$max_attempts" ]; then
			die "mise bootstrap failed — see output above. Safe to re-run: 'mise bootstrap --yes', or inspect state first with 'mise bootstrap status'."
		fi
		log "mise bootstrap failed (attempt $attempt/$max_attempts) — retrying in ${BOOTSTRAP_RETRY_DELAY_SECONDS}s"
		sleep "$BOOTSTRAP_RETRY_DELAY_SECONDS"
		attempt=$((attempt + 1))
	done
}

# --- gh auth: informational only, never interactive ----------------------
#
# Codespaces and most Coder images already export GITHUB_TOKEN or
# GH_TOKEN, which gh picks up automatically — no login step needed at all
# in that case. Where neither is present and gh isn't already
# authenticated, this only logs a reminder; it must never call
# `gh auth login` itself, since that opens an interactive device-code
# flow that would hang a non-interactive container build.
#
# gh extension installation is intentionally NOT handled here — #83 owns
# consolidating the (currently duplicated across install.sh /
# setup-osx.sh / setup.ps1 / setup.sh) `gh extension install` list into
# one auth-guarded task; re-adding any of those lines here would just be
# more of the mess #83 is meant to clean up. `az extension add` was
# duplicated the same way across those same scripts and isn't
# reintroduced here either.
check_gh_auth() {
	if ! command -v gh >/dev/null 2>&1; then
		log "gh CLI not on PATH (should have just been installed by mise bootstrap's [tools] — check 'mise bootstrap status' if this persists) — skipping auth check"
		return 0
	fi

	if gh auth status >/dev/null 2>&1; then
		log "gh CLI already authenticated"
	elif [ -n "${GITHUB_TOKEN:-}" ] || [ -n "${GH_TOKEN:-}" ]; then
		log "gh CLI not authenticated yet, but GITHUB_TOKEN/GH_TOKEN is set in the environment — gh will pick it up automatically"
	else
		log "gh CLI is not authenticated — run 'gh auth login' later (not run automatically here, since it prompts interactively)"
	fi
}

main() {
	check_os

	# Make sure a freshly-installed ~/.local/bin/mise resolves for the
	# rest of THIS script, regardless of whether the current shell's PATH
	# already includes it (see the .bashrc/.zshrc fix in this same PR for
	# why that isn't otherwise guaranteed on a bare Linux image).
	export PATH="$HOME/.local/bin:$PATH"

	install_mise
	link_repo_home
	detect_workspace_env
	link_mise_config
	select_workspace_env
	unlink_legacy_gitconfig
	adopt_workspace_gitconfig
	# Before bootstrap, which exits the script on failure: a shell that
	# can at least start cleanly matters more than either step's order.
	install_oh_my_zsh
	set_login_shell_zsh
	ensure_login_bash_reads_bashrc
	trust_and_bootstrap

	# mise bootstrap's [tools] step (gh, etc.) lands in the shims dir;
	# pick it up for the rest of this run.
	export PATH="$HOME/.local/share/mise/shims:$PATH"

	check_gh_auth

	log "done. Re-run this script any time — every step here is safe to repeat."
	log "Inspect state with: mise bootstrap status"
}

main "$@"
