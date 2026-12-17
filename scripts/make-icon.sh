#!/bin/bash
# Rebuilds packaging/AppIcon.icns (and the 1024 px master, packaging/AppIcon-1024.png) from scripts/make-icon.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="${TMPDIR:-/tmp}/lightpod-icon-$$.iconset"
swift scripts/make-icon.swift "$WORK"
cp "$WORK/icon_512x512@2x.png" packaging/AppIcon-1024.png
iconutil --convert icns --output packaging/AppIcon.icns "$WORK"
mv "$WORK" "$HOME/.Trash/lightpod-icon-$$.iconset"
echo "Wrote packaging/AppIcon.icns"
