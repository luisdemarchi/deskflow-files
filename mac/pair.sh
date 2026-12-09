#!/bin/bash
# Opens a pairing window: the first unknown client that connects within it is
# registered as trusted, then the window closes. Default: 5 minutes.
#
#   ./pair.sh          open for 5 minutes
#   ./pair.sh 10       open for 10 minutes
#   ./pair.sh --close  close it now
#   ./pair.sh --list   show paired clients
set -euo pipefail

APP_DIR="$HOME/Library/Application Support/deskflow-files"
PAIRING="$APP_DIR/pairing-until"
TRUSTED="$APP_DIR/trusted-clients"

count_trusted() { if [ -f "$TRUSTED" ]; then grep -c . "$TRUSTED" || true; else echo 0; fi; }

case "${1:-}" in
  --close)
    rm -f "$PAIRING"
    echo "Pairing window closed."
    ;;
  --list)
    if [ -s "$TRUSTED" ]; then cat "$TRUSTED"; else echo "No paired clients."; fi
    echo "To revoke a client, delete its line from: $TRUSTED"
    ;;
  *)
    MINUTES="${1:-5}"
    [ -d "$APP_DIR" ] || { echo "Run install.sh first." >&2; exit 1; }
    echo $(( $(date +%s) + MINUTES * 60 )) > "$PAIRING"
    echo "Pairing window open for $MINUTES minute(s). Run install.ps1 on Windows now."
    echo "Waiting for a new client... (Ctrl+C stops waiting; the window stays open until it expires)"
    BEFORE="$(count_trusted)"
    END=$(( $(date +%s) + MINUTES * 60 ))
    while [ "$(date +%s)" -lt "$END" ]; do
      NOW="$(count_trusted)"
      if [ "$NOW" -gt "$BEFORE" ]; then
        echo "Paired: $(tail -1 "$TRUSTED")"
        exit 0
      fi
      sleep 1
    done
    rm -f "$PAIRING"
    echo "Pairing window expired, no client paired."
    exit 1
    ;;
esac
