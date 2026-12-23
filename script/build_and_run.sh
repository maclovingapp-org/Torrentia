#!/usr/bin/env bash
# Torrentia's single project-local entry point: stop, build, launch the real .app.
#
#   ./script/build_and_run.sh [--debug] [--logs] [--telemetry] [--verify] [--no-build] [-- <app arguments>]
#
#   --debug      Build the Debug configuration (default: Release).
#   --logs       Stream Torrentia's unified log after launch (Ctrl-C to stop; the app keeps running).
#   --telemetry  Sample CPU and memory of the running app every 2 s for 60 s into build/telemetry.csv.
#                Local only: nothing is sent anywhere.
#   --verify     Confirm the real app bundle launched as a foreground app and keeps running.
#   --no-build   Launch the most recent build without rebuilding.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
CONFIG="Release"
LOGS=0; TELEMETRY=0; VERIFY=0; BUILD=1
APP_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug) CONFIG="Debug" ;;
    --logs) LOGS=1 ;;
    --telemetry) TELEMETRY=1 ;;
    --verify) VERIFY=1 ;;
    --no-build) BUILD=0 ;;
    --) shift; APP_ARGS=("$@"); break ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

BUNDLE_ID="com.macloving.torrentia"
DERIVED="$ROOT/build/DerivedData"
APP="$DERIVED/Build/Products/$CONFIG/Torrentia.app"

log() { printf '\033[1m[torrentia]\033[0m %s\n' "$*"; }

# 1. Stop an existing Torrentia safely: SIGTERM triggers a graceful quit that flushes resume
#    data; SIGKILL only if it hasn't exited after 15 s.
stop_existing() {
  local pids
  pids="$(pgrep -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" || true)"
  [[ -z "$pids" ]] && return 0
  log "Stopping running Torrentia (pid $pids)…"
  kill -TERM $pids 2>/dev/null || true
  for _ in $(seq 1 30); do
    pgrep -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" >/dev/null || { log "Stopped."; return 0; }
    sleep 0.5
  done
  log "Torrentia didn't exit in time; forcing it to stop."
  kill -KILL $pids 2>/dev/null || true
}

stop_existing

# 2. Build with a deterministic, project-local DerivedData.
if [[ $BUILD -eq 1 ]]; then
  ./script/build_dependencies.sh
  if [[ ! -d Torrentia.xcodeproj || project.yml -nt Torrentia.xcodeproj/project.pbxproj ]]; then
    command -v xcodegen >/dev/null || { echo "xcodegen is required: brew install xcodegen" >&2; exit 1; }
    xcodegen generate --quiet
  fi
  log "Building ${CONFIG}…"
  set +e
  xcodebuild -project Torrentia.xcodeproj -scheme Torrentia -configuration "$CONFIG" \
    -derivedDataPath "$DERIVED" -destination 'platform=macOS,arch=arm64' build >"$ROOT/build/last-build.log" 2>&1
  status=$?
  set -e
  if [[ $status -ne 0 ]]; then
    grep -E "error:|\*\* BUILD" "$ROOT/build/last-build.log" | tail -30
    echo "Build failed; full log: build/last-build.log" >&2
    exit $status
  fi
  log "Build succeeded."
fi

[[ -d "$APP" ]] || { echo "No app at $APP. Run without --no-build first." >&2; exit 1; }

# 3. Launch the real .app bundle (never the raw executable).
log "Launching $APP"
/usr/bin/open -n "$APP" --args "${APP_ARGS[@]+"${APP_ARGS[@]}"}"

wait_for_pid() {
  for _ in $(seq 1 40); do
    local p; p="$(pgrep -n -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" || true)"
    [[ -n "$p" ]] && { echo "$p"; return 0; }
    sleep 0.25
  done
  return 1
}

if [[ $VERIFY -eq 1 ]]; then
  PID="$(wait_for_pid)" || { echo "VERIFY FAILED: Torrentia did not start." >&2; exit 1; }
  EXE="$(ps -o comm= -p "$PID")"
  case "$EXE" in
    "$APP/Contents/MacOS/Torrentia") ;;
    *) echo "VERIFY FAILED: running executable is $EXE, expected inside $APP" >&2; exit 1 ;;
  esac
  sleep 8
  kill -0 "$PID" 2>/dev/null || { echo "VERIFY FAILED: Torrentia exited within 8 s." >&2; exit 1; }
  TYPE="$(lsappinfo info -app "$BUNDLE_ID" 2>/dev/null | grep -o 'type="[A-Za-z]*"' || true)"
  echo "$TYPE" | grep -qi foreground || { echo "VERIFY FAILED: not a foreground app ($TYPE)" >&2; exit 1; }
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist"))"
  log "VERIFIED: $APP (pid $PID, $VERSION) is running as a foreground app."
fi

if [[ $TELEMETRY -eq 1 ]]; then
  PID="$(wait_for_pid)"
  OUT="$ROOT/build/telemetry.csv"
  echo "seconds,cpu_percent,rss_mb" >"$OUT"
  log "Sampling CPU/memory for 60 s into build/telemetry.csv (local only)…"
  for i in $(seq 0 2 60); do
    read -r CPU RSS < <(ps -o %cpu=,rss= -p "$PID" | awk '{print $1, $2}')
    echo "$i,$CPU,$(awk "BEGIN {printf \"%.1f\", $RSS/1024}")" >>"$OUT"
    sleep 2
  done
  awk -F, 'NR>1 {c+=$2; if ($3>m) m=$3; n++} END {printf "[torrentia] mean CPU %.2f%%, peak RSS %.1f MB over %d samples\n", c/n, m, n}' "$OUT"
fi

if [[ $LOGS -eq 1 ]]; then
  log "Streaming logs (Ctrl-C to stop; Torrentia keeps running)…"
  exec /usr/bin/log stream --style compact --predicate 'subsystem == "com.macloving.torrentia"'
fi
