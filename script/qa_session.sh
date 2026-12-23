#!/usr/bin/env bash
# Drives a running QA-mode Torrentia through states and captures windows.
# Usage: source-able functions; see Docs/Testing.md.
QA_DIR="${QA_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/build/qa}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$QA_DIR"
qa() { "$ROOT/build/qa-cmd" "$@"; sleep "${QA_PAUSE:-1.2}"; }
# snap <name>: captures the frontmost Torrentia window (sheets are composited into their parent).
snap() {
  local name="$1"
  local wid
  wid="$("$ROOT/build/qa-windows" Torrentia 2>/dev/null | awk '$2 == 0 && $3 >= 300 {print $1; exit}')"
  [[ -n "$wid" ]] && screencapture -x -o -l"$wid" "$QA_DIR/$name.png" && echo "$QA_DIR/$name.png"
}
# snapall <name> [min-width]: captures every normal-level Torrentia window at least min-width points wide.
snapall() {
  local name="$1" min="${2:-300}" i=0
  while read -r wid layer w h rest; do
    [[ "$layer" == "0" && "${w%.*}" -ge "$min" ]] || continue
    local suffix=""; [[ $i -gt 0 ]] && suffix="-$i"
    screencapture -x -o -l"$wid" "$QA_DIR/$name$suffix.png" && echo "$QA_DIR/$name$suffix.png"
    i=$((i+1))
  done < <("$ROOT/build/qa-windows" Torrentia 2>/dev/null)
}
launch_qa() {
  # --qa-rtl → AppKit's own right-to-left simulation, which flips AppKit and SwiftUI together.
  local args=()
  for a in "$@"; do
    if [[ "$a" == "--qa-rtl" ]]; then args+=(-NSForceRightToLeftWritingDirection YES -AppleTextDirection YES); else args+=("$a"); fi
  done
  set -- "${args[@]}"
  pkill -TERM -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" 2>/dev/null; for _ in $(seq 1 30); do pgrep -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" >/dev/null || break; sleep 0.3; done; pkill -KILL -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" 2>/dev/null
  /usr/bin/open -n "$ROOT/build/DerivedData/Build/Products/${QA_CONFIG:-Debug}/Torrentia.app" --args -ApplePersistenceIgnoreState YES --qa-mode "$@"
}
# fixture_base: base URL of the running fixture swarm host (FIXTURE_DIR/host.json).
fixture_base() { python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['baseURL'])" "${FIXTURE_DIR:?set FIXTURE_DIR}/host.json"; }
