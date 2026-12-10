#!/bin/bash
# Build Resources/AppIcon.icns from scripts/make-icon.swift.
# Usage: scripts/make-icon.sh
set -euo pipefail
cd "$(dirname "$0")/.."

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

swift scripts/make-icon.swift "$TMP/icon_1024.png"

ICONSET="$TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
cp_resized() { sips -z "$1" "$1" "$TMP/icon_1024.png" --out "$ICONSET/$2.png" >/dev/null; }
cp_resized 16  icon_16x16
cp_resized 32  icon_16x16@2x
cp_resized 32  icon_32x32
cp_resized 64  icon_32x32@2x
cp_resized 128 icon_128x128
cp_resized 256 icon_128x128@2x
cp_resized 256 icon_256x256
cp_resized 512 icon_256x256@2x
cp_resized 512 icon_512x512
cp_resized 1024 icon_512x512@2x

mkdir -p Resources
iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
echo "wrote Resources/AppIcon.icns"
