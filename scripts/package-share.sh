#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if [ ! -d "$ROOT_DIR/build/TokenMeter.app" ]; then
    "$ROOT_DIR/scripts/build-app.sh"
fi

DIST_DIR="$ROOT_DIR/dist"
STAGE_DIR="$DIST_DIR/stage"
rm -rf "$STAGE_DIR" "$DIST_DIR/TokenMeter.dmg" "$DIST_DIR/TokenMeter.zip"
mkdir -p "$STAGE_DIR"

cp -R "$ROOT_DIR/build/TokenMeter.app" "$STAGE_DIR/TokenMeter.app"
ln -s /Applications "$STAGE_DIR/Applications"

cat > "$STAGE_DIR/README.txt" << 'EOF'
TokenMeter (macOS 15+, Apple Silicon)

Install:
1. Drag TokenMeter.app into Applications.
2. First launch (ad-hoc signed app): macOS Gatekeeper may block apps sent via Slack/AirDrop.
   Run this once in Terminal:
     xattr -cr /Applications/TokenMeter.app
   Then open TokenMeter from Applications (or Spotlight).
3. Optional: Click the menu bar icon -> Settings... and paste your
   WorkosCursorSessionToken cookie from cursor.com/dashboard for exact Cursor billing.
EOF

hdiutil create \
    -volname "TokenMeter" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DIST_DIR/TokenMeter.dmg"

ditto -c -k --sequesterRsrc --keepParent "$ROOT_DIR/build/TokenMeter.app" "$DIST_DIR/TokenMeter.zip"

rm -rf "$STAGE_DIR"

ls -lh "$DIST_DIR/TokenMeter.dmg" "$DIST_DIR/TokenMeter.zip"
