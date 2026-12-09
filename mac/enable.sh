#!/bin/bash
# Starts the agent again after disable.sh.
set -euo pipefail
LABEL="io.github.luisdemarchi.deskflow-files"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
[ -f "$PLIST" ] || { echo "Not installed. Run install.sh." >&2; exit 1; }
launchctl enable "gui/$(id -u)/$LABEL"
launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null || launchctl kickstart -k "gui/$(id -u)/$LABEL"
echo "deskflow-files enabled."
