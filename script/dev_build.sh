#!/usr/bin/env bash
# Developer helper: build one target and print only diagnostics.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TARGET="${1:-TorrentiaApp}"
CONFIG="${2:-Debug}"
xcodebuild -project Torrentia.xcodeproj -target "$TARGET" -configuration "$CONFIG" \
  SYMROOT="$ROOT/build/Products" OBJROOT="$ROOT/build/Intermediates" build 2>&1 \
  | grep -E "^(/.*(error|warning|note):|\*\* BUILD)" | grep -v "note: " | sort -u
