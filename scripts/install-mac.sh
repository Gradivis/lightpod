#!/bin/bash
# Builds LightPod (release), wraps it in a signed LightPod.app and installs it in /Applications, replacing any copy
# there. Never opens the app.
#
# Signing identity: $SIGN_IDENTITY, else the first line of ~/.config/lightpod/sign-identity, else ad hoc ("-").
# A real identity (e.g. "Apple Development: you@example.com (TEAMID)") keeps the microphone and screen-recording
# grants attached to LightPod across rebuilds; ad hoc works but macOS asks again after each rebuild.
# Build output goes to $BUILD_DIR (default .build in the repo).
set -euo pipefail
cd "$(dirname "$0")/.."
SCRATCH="${BUILD_DIR:-$PWD/.build}"
IDENTITY_FILE="$HOME/.config/lightpod/sign-identity"
IDENTITY="${SIGN_IDENTITY:-}"
[ -z "$IDENTITY" ] && [ -f "$IDENTITY_FILE" ] && IDENTITY="$(head -n 1 "$IDENTITY_FILE")"
IDENTITY="${IDENTITY:--}"
echo "Signing with: $IDENTITY"
# Extra arguments go to swift build (e.g. -j 1 while other lanes hold the build slots).
swift build -c release --product LightPod --scratch-path "$SCRATCH" "$@"
BIN="$SCRATCH/release"
APP="$SCRATCH/LightPod.app"
[ -d "$APP" ] && mv "$APP" "$HOME/.Trash/LightPod-build-$(date +%Y%m%d-%H%M%S).app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp packaging/Info.plist "$APP/Contents/Info.plist"
cp packaging/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp packaging/*.shortcut "$APP/Contents/Resources/"
cp "$BIN/LightPod" "$APP/Contents/MacOS/LightPod"
for bundle in "$BIN"/*.bundle; do [ -e "$bundle" ] && ditto "$bundle" "$APP/Contents/Resources/$(basename "$bundle")"; done
codesign --force --timestamp=none --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [ -d /Applications/LightPod.app ]; then
  "$LSREGISTER" -u /Applications/LightPod.app 2>/dev/null || true
  mv /Applications/LightPod.app "$HOME/.Trash/LightPod-$(date +%Y%m%d-%H%M%S).app"
fi
ditto "$APP" /Applications/LightPod.app
"$LSREGISTER" -u "$APP" 2>/dev/null || true
"$LSREGISTER" -f /Applications/LightPod.app 2>/dev/null || true
echo "Installed /Applications/LightPod.app"
