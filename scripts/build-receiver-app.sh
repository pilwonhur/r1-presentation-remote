#!/bin/zsh
# Builds "R1 Receiver.app", the menu-bar receiver for the presenting Mac (PRD §4.3).
#
#   scripts/build-receiver-app.sh            → build/R1 Receiver.app
#
# The relay address is copied in from config/relay.json (PRD ADDR-3); it can still be
# changed later in the app's menu.
#
# The app presses the arrow keys (like a hardware clicker), which macOS allows only after
# R1 Receiver is switched on under Privacy & Security → Accessibility.
#
# Signing: with no Developer ID on this Mac the app is signed ad hoc. macOS ties the
# Accessibility permission to that signature, so after each rebuild remove R1 Receiver from
# the Accessibility list and add it again.
# Set SIGN_IDENTITY to a stable certificate name to avoid that.
set -euo pipefail

ROOT="${0:A:h:h}"
OUT="$ROOT/build/R1 Receiver.app"
IDENTITY="${SIGN_IDENTITY:--}"

cd "$ROOT/mac"
swift build -c release --product R1Receiver
BIN="$(swift build -c release --show-bin-path)/R1Receiver"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN" "$OUT/Contents/MacOS/R1Receiver"
if [[ ! -f "$ROOT/config/relay.json" ]]; then
  echo "config/relay.json is missing. Copy config/relay.example.json to config/relay.json and set your relay address." >&2
  exit 1
fi
cp "$ROOT/config/relay.json" "$OUT/Contents/Resources/relay.json"

cat > "$OUT/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.r1presenter.receiver</string>
    <key>CFBundleName</key>
    <string>R1 Receiver</string>
    <key>CFBundleDisplayName</key>
    <string>R1 Receiver</string>
    <key>CFBundleExecutable</key>
    <string>R1Receiver</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
PLIST

codesign --force --sign "$IDENTITY" --identifier com.r1presenter.receiver "$OUT"
codesign --verify --strict "$OUT"
echo "Built: $OUT (signed with: $IDENTITY)"

# Install where Spotlight and Launchpad find apps. Skip with R1_NO_INSTALL=1.
if [[ "${R1_NO_INSTALL:-}" != "1" ]]; then
  DEST="/Applications"
  [[ -w "$DEST" ]] || DEST="$HOME/Applications"
  mkdir -p "$DEST"
  if pgrep -x R1Receiver >/dev/null; then
    echo "R1 Receiver is running; quit it from its menu before installing. Not installed." >&2
    exit 1
  fi
  rm -rf "$DEST/R1 Receiver.app"
  # Move rather than copy, so Spotlight shows only one "R1 Receiver".
  mv "$OUT" "$DEST/R1 Receiver.app"
  mdimport "$DEST/R1 Receiver.app" 2>/dev/null || true
  echo "Installed: $DEST/R1 Receiver.app (open it from Spotlight: R1 Receiver)"
fi
