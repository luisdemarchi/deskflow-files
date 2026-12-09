#!/bin/bash
# Builds and installs the deskflow-files Mac agent as a LaunchAgent.
# Re-running it rebuilds the binary and keeps the existing certificate and paired clients.
set -euo pipefail

LABEL="io.github.luisdemarchi.deskflow-files"
APP_DIR="$HOME/Library/Application Support/deskflow-files"
BIN="$APP_DIR/deskflow-files-mac"
CONFIG="$APP_DIR/config.json"
P12="$APP_DIR/server.p12"
CERT="$APP_DIR/server.crt"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/deskflow-files.log"
PORT="${PORT:-24801}"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
OPENSSL=/usr/bin/openssl   # LibreSSL: its PKCS#12 output is what macOS imports

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install the Xcode Command Line Tools: xcode-select --install" >&2
  exit 1
fi

mkdir -p "$APP_DIR" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
chmod 700 "$APP_DIR"

echo "Building..."
swiftc -O -swift-version 5 -o "$BIN.new" "$SRC_DIR/main.swift"
mv -f "$BIN.new" "$BIN"
codesign --force --sign - --identifier "$LABEL" "$BIN" >/dev/null 2>&1 || true

# Agent certificate (its identity on the network). Generated once, kept on re-install.
if [ ! -f "$P12" ]; then
  PASS="$($OPENSSL rand -hex 16)"
  KEY="$(mktemp)"
  $OPENSSL req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=deskflow-files $(scutil --get LocalHostName)" \
    -keyout "$KEY" -out "$CERT" 2>/dev/null
  $OPENSSL pkcs12 -export -inkey "$KEY" -in "$CERT" -out "$P12" -passout "pass:$PASS"
  rm -f "$KEY"
  printf '{\n  "port": %s,\n  "maxTotalMB": 4096,\n  "identityPassword": "%s"\n}\n' "$PORT" "$PASS" > "$CONFIG"
fi
touch "$APP_DIR/trusted-clients"
chmod 600 "$CONFIG" "$P12" "$APP_DIR/trusted-clients"
PORT="$(/usr/bin/python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("port",24801))' "$CONFIG")"
FINGERPRINT="$($OPENSSL x509 -in "$CERT" -outform der | shasum -a 256 | cut -d' ' -f1)"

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
launchctl enable "gui/$(id -u)/$LABEL"
launchctl bootstrap "gui/$(id -u)" "$PLIST"

sleep 1
if ! launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then
  echo "Agent did not start. See $LOG" >&2
  exit 1
fi

IPS="$(ifconfig | awk '/inet / && $2 != "127.0.0.1" {print $2}' | paste -sd ' ' -)"
PAIRED="$(grep -c . "$APP_DIR/trusted-clients" || true)"
cat <<EOF

deskflow-files Mac agent is running (port $PORT, mutual TLS).
  Log:             $LOG
  Paired clients:  $PAIRED  ($APP_DIR/trusted-clients)
  This Mac's certificate fingerprint (SHA-256):
    $FINGERPRINT

To pair a Windows PC:
  1. Here:        ./pair.sh            (opens a 5-minute pairing window)
  2. On Windows:  install.ps1 -Server <MAC_IP>:$PORT -ServerFingerprint $FINGERPRINT
     This Mac's IPs: $IPS
EOF
