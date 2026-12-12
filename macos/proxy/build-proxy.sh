#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)/Resources"
OUT_BIN="$OUT_DIR/dexbar-proxy-arm64"

mkdir -p "$OUT_DIR"

echo "Building dexbar-proxy-arm64 (linux/arm64, static)..."
(
    cd "$SCRIPT_DIR"
    GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build \
        -trimpath \
        -ldflags="-s -w" \
        -o "$OUT_BIN" \
        .
)
chmod 755 "$OUT_BIN"
ls -lh "$OUT_BIN"
