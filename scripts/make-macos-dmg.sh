#!/bin/bash
# Build a compressed, drag-to-Applications macOS installer DMG for XynxPixPro.
#
# Usage:
#   scripts/make-macos-dmg.sh               # builds release .app then creates dist/XynxPixPro.dmg
#   scripts/make-macos-dmg.sh --skip-build  # packages existing XynxPixPro.app directly

set -euo pipefail
cd "$(dirname "$0")/.."

SKIP_BUILD=0
if [ "${1:-}" = "--skip-build" ]; then
    SKIP_BUILD=1
fi

APP="XynxPixPro.app"
OUT_DIR="dist"
DMG_NAME="XynxPixPro.dmg"
DMG_PATH="$OUT_DIR/$DMG_NAME"
VOL_NAME="XynxPix Pro"

if [ "$SKIP_BUILD" -eq 0 ] || [ ! -d "$APP" ]; then
    bash scripts/make-macos-app.sh release
fi

# Ad-hoc code sign the bundle so Gatekeeper / local launch stays clean across machines.
if command -v codesign >/dev/null 2>&1; then
    codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
fi

mkdir -p "$OUT_DIR"
rm -f "$DMG_PATH"

STAGE_DIR="$(mktemp -d /tmp/xynxpixpro-dmg.XXXXXX)"
trap 'rm -rf "$STAGE_DIR"' EXIT

cp -R "$APP" "$STAGE_DIR/$APP"
ln -s /Applications "$STAGE_DIR/Applications"

# Set custom volume icon when AppIcon.icns exists.
if [ -f "Resources/AppIcon.icns" ]; then
    cp "Resources/AppIcon.icns" "$STAGE_DIR/.VolumeIcon.icns"
fi

echo "Creating $DMG_PATH ..."
hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH"

echo "Verifying $DMG_PATH ..."
hdiutil verify "$DMG_PATH"

ls -lh "$DMG_PATH"
echo "done: $DMG_PATH"
