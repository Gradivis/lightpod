#!/bin/bash
# Rebuilds packaging/LightPod Focus On.shortcut and LightPod Focus Off.shortcut: one "Set Focus" action each
# (Do Not Disturb on until turned off, and off), signed with `shortcuts sign --mode anyone` (needs this Mac's Apple
# Account and the internet) so Shortcuts will import them. The install script copies them into the app, and the
# Set-up card opens them; Shortcuts shows the action and asks before adding either.
set -euo pipefail
cd "$(dirname "$0")/.."
# Shortcuts signs through a helper that cannot read the per-process temp folder, so work in $BUILD_DIR (default
# .build in the repo).
WORK="${BUILD_DIR:-$PWD/.build}/lightpod-shortcuts-$$"
mkdir -p "$WORK"
/usr/bin/python3 -I - "$WORK" <<'EOF'
import plistlib, sys
folder = sys.argv[1]
for name, on in (("LightPod Focus On", True), ("LightPod Focus Off", False)):
    params = {"Enabled": 1 if on else 0,
              "FocusModes": {"Identifier": "com.apple.donotdisturb.mode.default", "DisplayString": "Do Not Disturb"}}
    if on:
        params["AssertionType"] = "Turned Off"
    workflow = {"WFWorkflowClientVersion": "2607.0.2", "WFWorkflowMinimumClientVersion": 900,
                "WFWorkflowMinimumClientVersionString": "900",
                "WFWorkflowIcon": {"WFWorkflowIconStartColor": 4292093695, "WFWorkflowIconGlyphNumber": 59511},
                "WFWorkflowImportQuestions": [], "WFWorkflowTypes": [], "WFWorkflowInputContentItemClasses": [],
                "WFWorkflowHasShortcutInputVariables": False,
                "WFWorkflowActions": [{"WFWorkflowActionIdentifier": "is.workflow.actions.dnd.set",
                                       "WFWorkflowActionParameters": params}]}
    with open(f"{folder}/{name}.unsigned.shortcut", "wb") as out:
        plistlib.dump(workflow, out, fmt=plistlib.FMT_BINARY)
EOF
for name in "LightPod Focus On" "LightPod Focus Off"; do
  /usr/bin/shortcuts sign --mode anyone --input "$WORK/$name.unsigned.shortcut" --output "$PWD/packaging/$name.shortcut"
done
mv "$WORK" "$HOME/.Trash/lightpod-shortcuts-$$"
echo "Wrote packaging/LightPod Focus On.shortcut and LightPod Focus Off.shortcut"
