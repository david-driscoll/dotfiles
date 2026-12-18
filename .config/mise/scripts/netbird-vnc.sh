#!/usr/bin/env bash
# Make this Mac reachable over NetBird's built-in VNC server (the VNC button
# on the dashboard's Peers page). Runs from [bootstrap.hooks] post-packages in
# config.macos.toml, after the hook that installs NetBird. Safe to rerun: it
# does nothing once the server is on and both permissions are granted.
#
# Two parts:
#
# 1. Turn the server on. It is a client setting (`--allow-server-vnc`, NetBird
#    v0.84.0+), saved in the profile. The flag only applies on `up`, so the
#    client reconnects once. Skipped unless NetBird is already connected: a
#    Mac that has not logged in yet would get an SSO prompt in the middle of
#    bootstrap, so that one is left for the next run.
#
# 2. Check the two macOS privacy grants NetBird needs. Screen Recording lets
#    it see the screen (without it the viewer shows only the wallpaper);
#    Accessibility lets it type and click (without it the viewer shows the
#    screen and ignores input). Nothing but an MDM profile can grant these, so
#    this opens the right System Settings pane and says what to switch on.
#    Reading the grants needs Full Disk Access for the terminal; without it
#    this prints the reminder and opens nothing.
#
# The per-connection approval prompt is left on (NetBird's default). For a Mac
# nobody sits at, clear "Require Connection Approval" under NetBird's
# Settings > VNC, or run `netbird up --disable-vnc-approval`.
set -euo pipefail

readonly BUNDLE_ID="io.netbird.client"
readonly TCC_DB="/Library/Application Support/com.apple.TCC/TCC.db"
readonly SETTINGS_URL="x-apple.systempreferences:com.apple.preference.security"

log() { echo "netbird-vnc: $*"; }

[ "$(uname -s)" = "Darwin" ] || exit 0
if ! command -v netbird >/dev/null 2>&1; then
	log "netbird is not installed; skipping"
	exit 0
fi

# --- 1. the VNC server -----------------------------------------------------
status="$(netbird status --json 2>/dev/null || true)"
field() { /usr/bin/python3 -c 'import json,sys
try:
    value = json.loads(sys.argv[1])
    for key in sys.argv[2].split("."):
        value = value[key]
    print(str(value).lower())
except Exception:
    print("")' "$status" "$1"; }

if [ "$(field vncServer.enabled)" = "true" ]; then
	log "VNC server already enabled"
elif [ "$(field management.connected)" != "true" ]; then
	log "NetBird is not connected; log in (netbird up), then rerun: bash $0"
elif [ "$(field vncServer.enabled)" = "" ]; then
	log "this NetBird client has no VNC server (needs v0.84.0 or later); skipping"
else
	log "enabling the VNC server (NetBird reconnects once)"
	netbird down >/dev/null
	netbird up --allow-server-vnc
fi

# --- 2. the macOS privacy grants -------------------------------------------
# auth_value 2 is "allowed". Prints granted, missing, or unknown (unreadable).
grant() {
	local value
	if ! value="$(/usr/bin/sqlite3 -readonly "$TCC_DB" "select auth_value from access where service='$1' and client='$BUNDLE_ID'" 2>/dev/null)"; then
		echo unknown
	elif [ "$value" = "2" ]; then
		echo granted
	else
		echo missing
	fi
}

check() {
	local service="$1" name="$2" anchor="$3"
	case "$(grant "$service")" in
	granted) log "$name: granted" ;;
	missing)
		log "$name: NOT granted. Turn on NetBird in System Settings > Privacy & Security > $name (opening it now)"
		open "$SETTINGS_URL?$anchor" || true
		;;
	*) log "$name: could not check (the terminal has no Full Disk Access). Make sure NetBird is on in System Settings > Privacy & Security > $name" ;;
	esac
}

check kTCCServiceScreenCapture "Screen Recording" Privacy_ScreenCapture
check kTCCServiceAccessibility "Accessibility" Privacy_Accessibility
