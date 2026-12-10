#!/bin/bash
# Fetch the official ONNX Runtime macOS arm64 dylib (MIT) into Vendor/onnxruntime/lib.
# The headers + LICENSE are committed; only the ~45MB dylib is fetched here.
set -euo pipefail
VER=1.32.0
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/Vendor/onnxruntime/lib"
if [ -f "$LIB/libonnxruntime.1.$VER.dylib" ]; then echo "onnxruntime already present"; exit 0; fi
mkdir -p "$LIB"
URL="https://github.com/microsoft/onnxruntime/releases/download/v$VER/onnxruntime-osx-arm64-$VER.tgz"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
echo "downloading $URL"
curl -sL "$URL" -o "$TMP/ort.tgz"
tar xzf "$TMP/ort.tgz" -C "$TMP"
cp "$TMP/onnxruntime-osx-arm64-$VER/lib/libonnxruntime.1.$VER.dylib" "$LIB/"
( cd "$LIB" && ln -sf "libonnxruntime.1.$VER.dylib" libonnxruntime.1.dylib && ln -sf libonnxruntime.1.dylib libonnxruntime.dylib )
echo "onnxruntime dylib installed to $LIB"
