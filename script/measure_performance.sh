#!/usr/bin/env bash
# Measures Torrentia's performance on this Mac and prints a Markdown table.
#
#   script/measure_performance.sh [--config Release|Debug] [--library N] [--fixture-dir DIR]
#
# Scenarios (each in its own state directory, never the user's library):
#   empty        cold launch with an empty library: time to window, time to engine ready,
#                idle CPU and memory after settling
#   library      N real torrents (default 1000; paused, generated locally): relaunch time,
#                idle CPU, memory, and frame pacing while scrolling the list end to end
#   active       with a running fixture swarm (--fixture-dir), CPU and memory while the four
#                fixture torrents download
# Apps are launched in the background (open -g) and driven only through QA notifications,
# so nothing types or clicks. Results depend on machine load, which is reported alongside.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG=Release; LIBRARY=1000; FIXTURE_DIR=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --config) CONFIG="$2"; shift ;;
    --library) LIBRARY="$2"; shift ;;
    --fixture-dir) FIXTURE_DIR="$2"; shift ;;
    *) echo "unknown option $1" >&2; exit 64 ;;
  esac
  shift
done
APP="$ROOT/build/DerivedData/Build/Products/$CONFIG/Torrentia.app"
[[ -d "$APP" ]] || { echo "Build first: ./script/build_and_run.sh --no-build is not enough; run a $CONFIG build" >&2; exit 1; }
WINDOWS="$ROOT/build/qa-windows"; QA="$ROOT/build/qa-cmd"
[[ -x "$WINDOWS" ]] || swiftc -O -o "$WINDOWS" "$ROOT/script/tools/windows.swift"
[[ -x "$QA" ]] || swiftc -O -o "$QA" "$ROOT/script/tools/qa.swift"
OUT="$ROOT/build/perf"; mkdir -p "$OUT"

now() { python3 -c 'import time;print(time.time())'; }
stop_app() {
  pkill -TERM -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" 2>/dev/null || true
  for _ in $(seq 1 60); do pgrep -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" >/dev/null || return 0; sleep 0.25; done
  pkill -KILL -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" 2>/dev/null || true
}
wait_window() {   # prints seconds from $1 until a Torrentia window ≥ 600 pt exists
  local start="$1"
  for _ in $(seq 1 600); do
    if "$WINDOWS" Torrentia 2>/dev/null | awk '$2 == 0 && $3 >= 600 {found=1} END {exit !found}'; then
      python3 -c "import time;print(round(time.time()-$start,2))"; return 0
    fi
    sleep 0.05
  done
  echo "timeout"
}
wait_engine() {   # seconds from $1 until the app logs that the engine started
  local start="$1" since="$2"
  for _ in $(seq 1 240); do
    local line
    line="$(/usr/bin/log show --info --style compact --start "$since" --predicate 'process == "Torrentia" AND eventMessage CONTAINS "Engine started with"' 2>/dev/null | grep "Engine started" | head -1 || true)"
    if [[ -n "$line" ]]; then
      local stamp; stamp="$(awk '{print $1" "$2}' <<<"$line")"
      python3 - "$stamp" "$start" <<'PY'
import sys,datetime
stamp=sys.argv[1]; start=float(sys.argv[2])
t=datetime.datetime.strptime(stamp[:26],"%Y-%m-%d %H:%M:%S.%f").timestamp()
print(round(t-start,2))
PY
      return 0
    fi
    sleep 0.5
  done
  echo "timeout"
}
sample() {        # sample <seconds> → "avgCPU% maxCPU% avgRSS_MB maxRSS_MB"
  local secs="$1" pid; pid="$(pgrep -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" | head -1)"
  for _ in $(seq 1 "$secs"); do ps -o %cpu=,rss= -p "$pid"; sleep 1; done |
    awk '{c+=$1; if($1>mc)mc=$1; r+=$2; if($2>mr)mr=$2; n++} END {printf "%.1f %.1f %.0f %.0f\n", c/n, mc, r/n/1024, mr/1024}'
}
launch() {        # launch <state-name> [extra args…]
  local name="$1"; shift
  /usr/bin/open -g -n "$APP" --args -ApplePersistenceIgnoreState YES --state-name "$name" --skip-onboarding --qa-mode "$@"
}
load() { sysctl -n vm.loadavg | awk '{print $2}'; }

echo "Measuring $APP ($CONFIG) on $(sysctl -n machdep.cpu.brand_string), $(sysctl -n hw.ncpu) cores, $(( $(sysctl -n hw.memsize) / 1073741824 )) GB"
stop_app

# --- empty library -------------------------------------------------------------------------
since="$(date '+%Y-%m-%d %H:%M:%S')"; t0="$(now)"; l0="$(load)"
launch Perf-Empty --reset-state
win="$(wait_window "$t0")"; eng="$(wait_engine "$t0" "$since")"
sleep 20
read -r ecpu emax erss ermax <<<"$(sample 30)"
q0="$(now)"; stop_app; quit="$(python3 -c "import time;print(round(time.time()-$q0,2))")"
echo "empty: window ${win}s engine ${eng}s idle cpu ${ecpu}% (max ${emax}%) rss ${erss} MB quit ${quit}s load ${l0}"

# --- large library -------------------------------------------------------------------------
echo "Preparing a $LIBRARY-torrent library (first run creates real torrents; can take minutes)…"
launch "Perf-Library-$LIBRARY" --fixture-library "$LIBRARY"
wait_window "$(now)" >/dev/null
# Ready when the app says so; builds that predate that log line on an existing library are
# treated as ready once the process has been idle (< 3% CPU) for 10 consecutive checks.
idle=0
for _ in $(seq 1 600); do
  n="$(/usr/bin/log show --style compact --last 30s --predicate 'process == "Torrentia" AND eventMessage CONTAINS "fixture library ready"' 2>/dev/null | grep -c "fixture library ready" || true)"
  [[ "$n" -gt 0 ]] && break
  pid="$(pgrep -f "$ROOT/build/[^ ]*/Torrentia.app/Contents/MacOS/Torrentia" | head -1)"
  cpu="$(ps -o %cpu= -p "$pid" 2>/dev/null | awk '{printf "%d", $1}')"
  if [[ -n "$cpu" && "$cpu" -lt 3 ]]; then idle=$((idle + 1)); else idle=0; fi
  [[ $idle -ge 10 ]] && break
  sleep 2
done
sleep 5; stop_app
since="$(date '+%Y-%m-%d %H:%M:%S')"; t0="$(now)"; l1="$(load)"
launch "Perf-Library-$LIBRARY"
lwin="$(wait_window "$t0")"; leng="$(wait_engine "$t0" "$since")"
sleep 30
read -r lcpu lmax lrss lrmax <<<"$(sample 30)"
bench_since="$(date '+%Y-%m-%d %H:%M:%S')"
"$QA" "scroll-bench"; sleep 12
bench="$(/usr/bin/log show --style compact --start "$bench_since" --predicate 'process == "Torrentia" AND eventMessage CONTAINS "scroll-bench"' 2>/dev/null | sed -n 's/.*scroll-bench //p' | tail -1)"
q0="$(now)"; stop_app; lquit="$(python3 -c "import time;print(round(time.time()-$q0,2))")"
echo "library: window ${lwin}s engine ${leng}s idle cpu ${lcpu}% (max ${lmax}%) rss ${lrss} MB quit ${lquit}s load ${l1}"
echo "scroll: $bench"

# --- active transfers ----------------------------------------------------------------------
acpu=""; arss=""; amax=""; l2=""
if [[ -n "$FIXTURE_DIR" && -f "$FIXTURE_DIR/host.json" ]]; then
  args=(); while read -r url; do args+=(--qa-add-url "$url"); done < <(python3 -c "import json,sys;[print(u) for u in json.load(open(sys.argv[1]))['torrents'].values()]" "$FIXTURE_DIR/host.json")
  l2="$(load)"
  launch Perf-Active --reset-state --allow-local-fixtures "${args[@]}"
  wait_window "$(now)" >/dev/null; sleep 10
  read -r acpu amax arss armax <<<"$(sample 30)"
  stop_app
  echo "active: cpu ${acpu}% (max ${amax}%) rss ${arss} MB (max ${armax}) load ${l2}"
fi

python3 - "$OUT/results.json" <<PY
import json,sys
json.dump({"empty":{"window":"$win","engine":"$eng","cpu":"$ecpu","cpuMax":"$emax","rssMB":"$erss","quit":"$quit","load":"$l0"},
 "library":{"count":$LIBRARY,"window":"$lwin","engine":"$leng","cpu":"$lcpu","cpuMax":"$lmax","rssMB":"$lrss","quit":"$lquit","load":"$l1",
            "scroll":json.loads('''${bench:-{\}}''')},
 "active":{"cpu":"$acpu","cpuMax":"$amax","rssMB":"$arss","load":"$l2"}}, open(sys.argv[1],"w"), indent=2)
print("wrote", sys.argv[1])
PY
