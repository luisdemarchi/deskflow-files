#!/bin/bash
# Stops and removes the deskflow-files Mac agent.
set -euo pipefail

LABEL="io.github.luisdemarchi.deskflow-files"
launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
launchctl enable "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Library/Application Support/deskflow-files"
rm -f "$HOME/Library/Logs/deskflow-files.log"
echo "deskflow-files removed."
