#!/bin/zsh
# Installs the relay server on the Mac mini (PRD §5, REL-1..REL-7). Run it ON the Mac mini,
# from a copy of this project, as the user that stays logged in there.
#
#   scripts/install-relay-macmini.sh            install or update, then start
#   scripts/install-relay-macmini.sh --serve    also publish it on the tailnet with Tailscale Serve
#   scripts/install-relay-macmini.sh --uninstall
#
# What it does:
#   - builds r1-relay and copies it to ~/Library/Application Support/R1Relay/
#   - runs it as a LaunchAgent (starts at login, restarted if it exits), listening on
#     127.0.0.1:18787 only, with its own log in ~/Library/Logs/R1Relay/ (REL-7)
#   - with --serve: maps https://<this Mac mini>.<tailnet>.ts.net/r1 to it (port 443,
#     path /r1, so other services on port 443 keep working), tailnet-only; Funnel is NOT
#     enabled (REL-4). The path must match "url" in config/relay.json.
set -euo pipefail

ROOT="${0:A:h:h}"
PORT="${R1_RELAY_PORT:-18787}"  # an uncommon port; 8787 is often taken by other local services
LABEL="com.r1presenter.relay"
APP_DIR="$HOME/Library/Application Support/R1Relay"
LOG_DIR="$HOME/Library/Logs/R1Relay"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
TS="$(command -v tailscale || echo /Applications/Tailscale.app/Contents/MacOS/Tailscale)"

if [[ "${1:-}" == "--uninstall" ]]; then
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  echo "Relay stopped and removed. Remove its Serve mapping yourself if you added one:"
  echo "  \"$TS\" serve --https=443 --set-path=/r1 off"
  exit 0
fi

cd "$ROOT/mac"
swift build -c release --product r1-relay
mkdir -p "$APP_DIR" "$LOG_DIR" "$HOME/Library/LaunchAgents"
cp "$(swift build -c release --show-bin-path)/r1-relay" "$APP_DIR/r1-relay"
codesign --force --sign - "$APP_DIR/r1-relay"

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP_DIR/r1-relay</string>
        <string>--host</string><string>127.0.0.1</string>
        <string>--port</string><string>$PORT</string>
    </array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ProcessType</key><string>Interactive</string>
    <key>StandardOutPath</key><string>$LOG_DIR/relay.log</string>
    <key>StandardErrorPath</key><string>$LOG_DIR/relay.log</string>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
sleep 1
# Refuse to start on a port another program already uses (it would loop on "address in use"
# while Tailscale sends relay traffic to that other program).
if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  echo "Port $PORT is already used by another program:" >&2
  lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >&2
  echo "Pick a free port:  R1_RELAY_PORT=<port> $0 ${1:-}" >&2
  rm -f "$PLIST"
  exit 1
fi
launchctl bootstrap "gui/$(id -u)" "$PLIST"
sleep 1
# The relay speaks only WebSocket, so a plain HTTP request gets no reply; test the port instead.
if nc -z -G 3 127.0.0.1 "$PORT" 2>/dev/null; then
  echo "Relay is listening on 127.0.0.1:$PORT (log: $LOG_DIR/relay.log)"
else
  echo "Relay did not answer on 127.0.0.1:$PORT — check $LOG_DIR/relay.log" >&2
  exit 1
fi

echo
echo "Keep this Mac mini awake (REL-7): System Settings → Energy → prevent automatic sleeping,"
echo "or run:  sudo pmset -a sleep 0"

if [[ "${1:-}" == "--serve" ]]; then
  # Publish under a path of port 443 so other services on this host keep their own paths.
  # Must match the path in config/relay.json ("url").
  SERVE_PATH="${R1_RELAY_PATH:-/r1}"
  SERVE_JSON="$("$TS" serve status --json 2>/dev/null || echo '{}')"
  if print -r -- "$SERVE_JSON" | grep -q "\"$SERVE_PATH\""; then
    # The path is this project's own; replace it so it points at the current port.
    echo "Replacing the existing Tailscale Serve route at $SERVE_PATH"
    "$TS" serve --https=443 --set-path="$SERVE_PATH" off
  fi
  if ! print -r -- "$SERVE_JSON" | grep -q '"443"' && lsof -nP -iTCP:443 -sTCP:LISTEN >/dev/null 2>&1; then
    echo
    echo "Another program (not Tailscale Serve) listens on port 443 here, so Serve cannot share it:"
    lsof -nP -iTCP:443 -sTCP:LISTEN
    exit 1
  fi
  "$TS" serve --bg --https=443 --set-path="$SERVE_PATH" "http://127.0.0.1:$PORT"
  echo
  "$TS" serve status
else
  echo
  echo "To publish it on the tailnet (tailnet only, not the internet), run:"
  echo "  \"$TS\" serve --bg --https=443 --set-path=/r1 http://127.0.0.1:$PORT"
  echo "or re-run this script with --serve."
fi
