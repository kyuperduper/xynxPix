#!/bin/bash
# Fetch optional open-source ONNX models for XynxPixPro high-precision masks:
#   1. face_parsing.onnx     — BiSeNet (CelebAMask-HQ 19-class, [1,3,512,512], MIT)
#   2. portrait_matting.onnx — MODNet photographic portrait matte ([1,3,512,512], Apache-2.0)
#
# Both models are completely optional: OnnxDetector automatically enables them
# when present in Resources/models/ and falls back to MediaPipe landmarks +
# selfie_multiclass when absent.
#
# Usage:
#   bash scripts/fetch-open-models.sh [--parsing-url URL] [--matting-url URL]

set -euo pipefail
cd "$(dirname "$0")/.."

DEST="Resources/models"
mkdir -p "$DEST"

# Default public open-source ONNX mirrors (override via env or flags)
PARSING_URL="${XYNX_FACE_PARSING_URL:-https://huggingface.co/jonathandinu/face-parsing/resolve/main/onnx/model.onnx}"
MATTING_URL="${XYNX_PORTRAIT_MATTING_URL:-https://huggingface.co/onnx-community/MODNet/resolve/main/onnx/model.onnx}"

while [ $# -gt 0 ]; do
    case "$1" in
        --parsing-url) PARSING_URL="$2"; shift 2 ;;
        --matting-url) MATTING_URL="$2"; shift 2 ;;
        -h|--help)
            echo "Usage: $0 [--parsing-url URL] [--matting-url URL]"
            echo "Downloads optional open-source ONNX models into $DEST/."
            exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

fetch_if_missing() {
    local name="$1"
    local url="$2"
    local target="$DEST/$name"
    if [ -f "$target" ]; then
        echo "[ok] $target already present ($(du -h "$target" | awk '{print $1}'))"
        return 0
    fi
    echo "[fetch] $name <- $url"
    local tmp="${target}.part"
    if curl -fL --retry 2 --connect-timeout 15 -o "$tmp" "$url"; then
        mv "$tmp" "$target"
        echo "[saved] $target ($(du -h "$target" | awk '{print $1}'))"
    else
        rm -f "$tmp"
        echo "[warn] failed to download $name; OnnxDetector will use MediaPipe fallback" >&2
        return 1
    fi
}

fetch_if_missing "face_parsing.onnx" "$PARSING_URL" || true
fetch_if_missing "portrait_matting.onnx" "$MATTING_URL" || true

echo "Models in $DEST:"
ls -lh "$DEST"/*.onnx 2>/dev/null || true
