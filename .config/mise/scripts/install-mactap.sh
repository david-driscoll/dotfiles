#!/usr/bin/env bash
# Install MacTap (https://github.com/jaskirat1616/mactap-app), which has no
# Homebrew cask. Runs from [bootstrap.hooks] post-packages in
# config.macos.toml. Does nothing when /Applications/MacTap.app is already
# the pinned version; otherwise installs or replaces it.
#
# The download is pinned to one release and checked against the zip's
# SHA-256. Renovate updates TAG and SHA256 together (customManagers in
# renovate.json, github-release-attachments datasource); keep the
# `# renovate:` comment directly above them.
set -euo pipefail

# renovate: datasource=github-release-attachments depName=jaskirat1616/mactap-app
readonly TAG="v2.1.2"
readonly SHA256="6abda22fabaf0fd79518f9006271f1ea570c0d4418a46666b7f3e062de5da636"
readonly VERSION="${TAG#v}"
readonly URL="https://github.com/jaskirat1616/mactap-app/releases/download/${TAG}/MacTap-${VERSION}.zip"
readonly APP="/Applications/MacTap.app"

installed="$(defaults read "$APP/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || true)"
[ "$installed" = "$VERSION" ] && exit 0

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fsSL --retry 3 -o "$tmp/MacTap.zip" "$URL"
echo "$SHA256  $tmp/MacTap.zip" | shasum -a 256 -c - >/dev/null
ditto -x -k "$tmp/MacTap.zip" "$tmp/out"
# The app is Developer ID signed and notarized; refuse anything that isn't.
spctl --assess --type execute "$tmp/out/MacTap.app"
if [ -d "$APP" ]; then
	osascript -e 'quit app id "'"$(defaults read "$APP/Contents/Info.plist" CFBundleIdentifier)"'"' 2>/dev/null || true
	rm -rf "$APP"
fi
ditto "$tmp/out/MacTap.app" "$APP"
echo "installed MacTap $VERSION${installed:+ (was $installed)}"
