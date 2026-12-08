#!/usr/bin/env bash
# Assemble XynxPixPro.app from the SwiftPM release binary (ad-hoc signed).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

swift build -c release

APP="dist/XynxPixPro.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp ".build/release/XynxPixPro" "$APP/Contents/MacOS/XynxPixPro"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>XynxPixPro</string>
    <key>CFBundleDisplayName</key>
    <string>XynxPixPro</string>
    <key>CFBundleIdentifier</key>
    <string>app.xynxpix.pro</string>
    <key>CFBundleExecutable</key>
    <string>XynxPixPro</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --deep -s - "$APP"
echo "built $APP"
"$APP/Contents/MacOS/XynxPixPro" list | head -n 3
