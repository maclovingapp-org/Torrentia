#!/usr/bin/env bash
# Visual QA helper: launches the built app with QA arguments, waits, and captures every
# Torrentia window with screencapture (window-only, no shadow).
#
#   script/qa_capture.sh <output-name> <wait-seconds> [app arguments…]
#
# Env: QA_DIR (default build/qa), QA_CONFIG (Debug|Release, default Debug), QA_KEEP=1 to leave it running.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAME="$1"; WAIT="$2"; shift 2
QA_DIR="${QA_DIR:-$ROOT/build/qa}"
CONFIG="${QA_CONFIG:-Debug}"
APP="$ROOT/build/DerivedData/Build/Products/$CONFIG/Torrentia.app"
mkdir -p "$QA_DIR"
if pgrep -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" >/dev/null; then
  kill -TERM $(pgrep -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia") 2>/dev/null || true
  for _ in $(seq 1 30); do pgrep -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" >/dev/null || break; sleep 0.3; done
  pkill -KILL -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" 2>/dev/null || true
fi
/usr/bin/open -n "$APP" --args --qa-mode "$@"
sleep "$WAIT"
i=0
while read -r wid layer rest; do
  [[ "$layer" == "0" ]] || continue
  suffix=""; if [[ $i -gt 0 ]]; then suffix="-$i"; fi
  out="$QA_DIR/$NAME$suffix.png"
  screencapture -x -o -l"$wid" "$out" && echo "$out"
  i=$((i+1))
done < <(swift "$ROOT/script/tools/windows.swift" Torrentia 2>/dev/null | grep -E '^[0-9]+ [0-9]+ ')
[[ "${QA_KEEP:-0}" == "1" ]] || { kill -TERM $(pgrep -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia") 2>/dev/null || true; }
