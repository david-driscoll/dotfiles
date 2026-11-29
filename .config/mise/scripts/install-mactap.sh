#!/usr/bin/env bash
# Install MacTap (https://github.com/jaskirat1616/mactap-app), which has no
# Homebrew cask. Runs from [bootstrap.hooks] post-packages in
# config.macos.toml. Does nothing once /Applications/MacTap.app exists;
# MacTap updates itself after that.
#
# The download is pinned to one release and checked against the SHA-256
# GitHub publishes for the asset. To move to a newer release, update both:
#   gh api repos/jaskirat1616/mactap-app/releases/latest -q '.assets[]|.name+" "+.digest'
set -euo pipefail

readonly VERSION="2.1.2"
readonly SHA256="6abda22fabaf0fd79518f9006271f1ea570c0d4418a46666b7f3e062de5da636"
readonly URL="https://github.com/jaskirat1616/mactap-app/releases/download/v${VERSION}/MacTap-${VERSION}.zip"
readonly APP="/Applications/MacTap.app"

[ -d "$APP" ] && exit 0

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fsSL --retry 3 -o "$tmp/MacTap.zip" "$URL"
echo "$SHA256  $tmp/MacTap.zip" | shasum -a 256 -c - >/dev/null
ditto -x -k "$tmp/MacTap.zip" "$tmp/out"
# The app is Developer ID signed and notarized; refuse anything that isn't.
spctl --assess --type execute "$tmp/out/MacTap.app"
ditto "$tmp/out/MacTap.app" "$APP"
echo "installed MacTap $VERSION"
