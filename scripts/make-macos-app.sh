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

BUILD_ARGS=(-c "$CONFIG")
if [ -n "${XYNXPIX_BUILD_DIR:-}" ]; then
    BUILD_ARGS+=(--scratch-path "$XYNXPIX_BUILD_DIR")
fi
swift build "${BUILD_ARGS[@]}"
BIN="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/XynxPixPro"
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
    <key>NSPhotoLibraryUsageDescription</key><string>사용자가 연결한 USB 카메라의 새 촬영 사진을 이 Mac에 받습니다. 사진 앱 보관함은 읽거나 수정하지 않습니다.</string>
    <key>NSPrincipalClass</key>        <string>NSApplication</string>
    <key>LSApplicationCategoryType</key> <string>public.app-category.photography</string>
</dict>
</plist>
PLIST

# Apple ImageCaptureCore requires Hardened Runtime and the Photos Library
# entitlement even when the app never opens the user's Photos library.
# Sign nested vendor code first; avoid --deep signing which drops its identity
# and can strip the app entitlements on a later package step.
SIGN_IDENTITY="${XYNXPIX_SIGN_IDENTITY:--}"
if [ "$SIGN_IDENTITY" = "-" ]; then
    # An ad-hoc signer has no TeamID. Hardened library validation would
    # reject the app's bundled ONNX library; do not weaken it in a signed build.
    # This preserves the existing local-only package for watch-folder QA.
    /usr/libexec/PlistBuddy -c 'Add :XynxPixUSBPackage bool false' "$APP/Contents/Info.plist"
    codesign --force --sign - --timestamp=none "$APP/Contents/Frameworks/$(basename "$ORT_DYLIB")"
    codesign --force --sign - --timestamp=none "$APP"
    echo "Ad-hoc bundle: folder intake only; set XYNXPIX_SIGN_IDENTITY for signed USB tethering."
else
    /usr/libexec/PlistBuddy -c 'Add :XynxPixUSBPackage bool true' "$APP/Contents/Info.plist"
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$APP/Contents/Frameworks/$(basename "$ORT_DYLIB")"
    codesign --force --options runtime --sign "$SIGN_IDENTITY" --timestamp \
        --entitlements Resources/XynxPixPro.entitlements "$APP"
fi
codesign --verify --deep --strict "$APP"
# Validate the same staged executable and its actual bundled rpath before a
# user double-clicks. ortsmoke runs one zero-input bundled-model inference
# without creating an AppKit window or personal store.
test -L "$APP/Contents/Frameworks/libonnxruntime.1.dylib"
otool -L "$APP/Contents/MacOS/XynxPixPro" | grep -F '@rpath/libonnxruntime.1.dylib' >/dev/null
"$APP/Contents/MacOS/XynxPixPro" ortsmoke "$APP/Contents/Resources/models/selfie_multiclass.onnx"

echo "built $APP  (config: $CONFIG)"
echo "launch:  open ./$APP"
