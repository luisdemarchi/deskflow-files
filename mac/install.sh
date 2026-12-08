#!/bin/bash
# Builds and installs the deskflow-files Mac agent as a LaunchAgent.
# Re-running it rebuilds the binary and keeps the existing token.
set -euo pipefail

LABEL="io.github.luisdemarchi.deskflow-files"
APP_DIR="$HOME/Library/Application Support/deskflow-files"
BIN="$APP_DIR/deskflow-files-mac"
CONFIG="$APP_DIR/config.json"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/deskflow-files.log"
PORT="${PORT:-24801}"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install the Xcode Command Line Tools: xcode-select --install" >&2
  exit 1
fi

mkdir -p "$APP_DIR" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

echo "Building..."
swiftc -O -swift-version 5 -o "$BIN.new" "$SRC_DIR/main.swift"
mv -f "$BIN.new" "$BIN"
codesign --force --sign - --identifier "$LABEL" "$BIN" >/dev/null 2>&1 || true

if [ ! -f "$CONFIG" ]; then
  TOKEN="$(openssl rand -hex 24)"
  printf '{\n  "port": %s,\n  "token": "%s",\n  "maxTotalMB": 4096\n}\n' "$PORT" "$TOKEN" > "$CONFIG"
fi
chmod 600 "$CONFIG"
TOKEN="$(/usr/bin/python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["token"])' "$CONFIG")"
PORT="$(/usr/bin/python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("port",24801))' "$CONFIG")"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BIN</string>
    <string>--config</string>
    <string>$CONFIG</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>$LOG</string>
  <key>StandardOutPath</key><string>$LOG</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

sleep 1
if ! launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then
  echo "Agent did not start. See $LOG" >&2
  exit 1
fi

IPS="$(ifconfig | awk '/inet / && $2 != "127.0.0.1" {print $2}' | paste -sd ' ' -)"
cat <<EOF

deskflow-files Mac agent is running (port $PORT).
  Log:    $LOG
  Config: $CONFIG

On Windows, run (PowerShell), using this Mac's IP ($IPS):

  .\\install.ps1 -Server <MAC_IP>:$PORT -Token $TOKEN

If macOS asks whether deskflow-files-mac may accept incoming connections, click Allow.
EOF
