#!/usr/bin/env bash
# Sync the global APM configuration only when something it depends on changed.
# config.coder.toml runs it from `mise bootstrap`, through mise, so apm and yq
# are on PATH.
#
#   apm-sync-if-changed.sh           start a sync in the background if needed
#   apm-sync-if-changed.sh --wait    the same, in the foreground
#   apm-sync-if-changed.sh --stamp   print the current inputs' stamp and exit
#
# The Coder workspace image build runs `--wait`, so the home it ships carries a
# matching stamp and a workspace started from it syncs nothing.
set -euo pipefail

DOTFILES="${DOTFILES_DIR:-$HOME/dotfiles}"
MANIFEST="$HOME/.apm/apm.yml"
STAMP_FILE="$HOME/.apm/.sync-stamp"
STATE_DIR="$HOME/.local/state/dotfiles"
LOG="$STATE_DIR/apm-sync.log"

log() {
	printf '[apm:sync-bootstrap] %s\n' "$*"
}

# Only the parts of the manifest APM acts on: the image build writes its own
# copy, because the persona's is encrypted, and a comment must not count.
stamp() {
	{
		yq -o=json -I=0 '{"targets": .targets, "dependencies": .dependencies, "includes": .includes}' "$MANIFEST"
		git -C "$DOTFILES" rev-parse HEAD:ai HEAD:agents
		git -C "$DOTFILES" diff HEAD -- ai agents
		git -C "$DOTFILES" ls-files --others --exclude-standard -- ai agents
		apm --version
	} | sha256sum | cut -d' ' -f1
}

# Stamped with what the inputs were when the sync STARTED, so an edit made
# while it runs is picked up next time.
sync_now() {
	local wanted="$1"
	mise run apm:sync-global
	printf '%s\n' "$wanted" >"$STAMP_FILE"
	log "synced"
}

main() {
	local mode="${1:-}" wanted
	wanted="$(stamp)"
	if [ "$mode" = "--stamp" ]; then
		printf '%s\n' "$wanted"
		return 0
	fi
	if [ "$(cat "$STAMP_FILE" 2>/dev/null || true)" = "$wanted" ]; then
		log "nothing changed since the last sync — skipping"
		return 0
	fi
	if [ "$mode" = "--wait" ]; then
		sync_now "$wanted"
		return 0
	fi
	mkdir -p "$STATE_DIR"
	# setsid and no inherited descriptors: the Coder agent waits for a startup
	# script's output to close, and would otherwise wait for the whole sync.
	setsid flock --nonblock "$STATE_DIR/apm-sync.lock" \
		bash "${BASH_SOURCE[0]}" --wait </dev/null >"$LOG" 2>&1 &
	log "agent skills changed — syncing in the background (log: $LOG)"
}

main "$@"
