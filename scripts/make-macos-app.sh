#!/bin/bash
# Package the SwiftPM executable as a proper macOS .app bundle.
#
# A bare `swift run` binary launched from the terminal does not sustain the
# AppKit run loop (the window flashes/doesn't appear and the process exits),
# because LaunchServices never gives it a GUI app context. Wrapping the built
# binary in XynxPixPro.app with an Info.plist (NSPrincipalClass = NSApplication)
# and launching via `open` fixes that and makes it Dock-visible + double-clickable.
#
# Usage: scripts/make-macos-app.sh [debug|release]   (default: debug)

set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-debug}"
APP="XynxPixPro.app"

# ONNX Runtime dylib is gitignored; fetch it if missing.
scripts/fetch-onnxruntime.sh

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/XynxPixPro"
[ -x "$BIN" ] || { echo "binary not found: $BIN" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/XynxPixPro"

[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# ONNX Runtime dylib → Frameworks (the executable's @rpath/../Frameworks).
ORT_DYLIB="$(ls Vendor/onnxruntime/lib/libonnxruntime.1.*.dylib | head -1)"
cp "$ORT_DYLIB" "$APP/Contents/Frameworks/"
( cd "$APP/Contents/Frameworks" && ln -sf "$(basename "$ORT_DYLIB")" libonnxruntime.1.dylib )

# ONNX models → Resources/models (OnnxDetector resolves Bundle Resources/models).
mkdir -p "$APP/Contents/Resources/models"
cp Resources/models/*.onnx "$APP/Contents/Resources/models/"

# Bundled sample portraits → Resources/samples (used for preset preview cards & demo loading).
if [ -d Resources/samples ]; then
    mkdir -p "$APP/Contents/Resources/samples"
    cp Resources/samples/*.jpg "$APP/Contents/Resources/samples/"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>XynxPix Pro</string>
    <key>CFBundleDisplayName</key>     <string>XynxPix Pro</string>
    <key>CFBundleIdentifier</key>      <string>com.xynx.pixpro</string>
    <key>CFBundleExecutable</key>      <string>XynxPixPro</string>
    <key>CFBundleIconFile</key>        <string>AppIcon</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>0.1.0</string>
    <key>CFBundleVersion</key>         <string>1</string>
    <key>LSMinimumSystemVersion</key>  <string>14.0</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>NSPrincipalClass</key>        <string>NSApplication</string>
    <key>LSApplicationCategoryType</key> <string>public.app-category.photography</string>
</dict>
</plist>
PLIST

echo "built $APP  (config: $CONFIG)"
echo "launch:  open ./$APP"
