# Performance

Measured with `script/measure_performance.sh --fixture-dir <fixture host dir>` on
2026-09-27, Release build 1.0.0 (1), Apple M5 Pro (18 cores, 48 GB), 144 Hz display.

**Conditions:** the Mac was shared with several other projects' builds and test runs; the
1-minute load average during each scenario is listed. Numbers on an idle machine should be equal
or better. Nothing was tuned for the benchmark.

| Scenario | Metric | Result | Load avg |
| --- | --- | --- | --- |
| Cold launch, empty library | open → main window | 1.26 s | 18.2 |
| | open → engine running | 1.13 s | |
| | idle CPU (30 s, after 20 s settle) | 0.0 % avg, 0.0 % max | |
| | memory (RSS) | 162 MB | |
| | quit (SIGTERM → exited, resume data flushed) | 0.96 s | |
| Relaunch, 1,000-torrent library | open → main window | 0.82 s | 11.9 |
| | open → engine running with 1,000 torrents restored | 0.76 s | |
| | idle CPU (30 s, after 30 s settle) | 0.0 % avg, 0.2 % max | |
| | memory (RSS) | 197 MB | |
| | quit with 1,000 torrents | 0.89 s | |
| Scrolling the 1,000-row list end to end and back in 8 s (≈13,000 pt/s) | frames rendered | 630 in 8.0 s (≈79 fps) | 11.9 |
| | median / p95 / p99 / max frame interval | 10.4 / 24.7 / 27.7 / 33.8 ms | |
| | frames longer than 1.5 × 6.9 ms | 314 of 630 | |
| Active transfers (4 fixture torrents downloading from the local swarm) | CPU | 1.5 % avg, 6.3 % max | 11.4 |
| | memory (RSS) | 187 MB (max 192 MB) | |

The launch measurements are wall-clock from `open` to the first ≥ 600-point Torrentia window
(polled every 50 ms) and to the engine's "Engine started with N torrents" log line; they include
LaunchServices overhead. The 1,000-torrent library consists of real, locally generated v1
torrents (two-thirds with data present, one-third missing), all paused; the count restored at
relaunch was confirmed from the log ("Engine started with 1000 torrents, 0 failures").

## What keeps it cheap

* Status arrives incrementally (`post_torrent_updates` → only changed torrents), and each row is
  its own observable object, so a tick invalidates only rows whose values changed.
* The refresh interval adapts: 1 s while visible and active, slower when idle, hidden, or in
  Low Power Mode.
* Rows have a fixed height, so the table doesn't measure rows as they scroll into view.
* Background checks run only for features that are switched on.
* Resume data is saved only when modified, debounced, off the main actor.

## Audit of 2026-10-07

Release builds of commit `f0f6fdf` ("old") and the audited tree ("new"), same Mac, measured
alternately so both saw similar load. Single runs on this shared Mac vary a lot, so only
differences that held in every round are claimed.

**Scrolling** the 1,000-row list end to end and back in 8 s (`scroll-bench`, comfortable rows,
144 Hz display, three alternating rounds, 1-minute load 4–14):

| | old | new |
| --- | --- | --- |
| frames delivered (of ~1,150 possible) | 607–839 | 869–910 |
| p95 / p99 frame interval | 18.6–24.6 / 34–44 ms | 15.7–17.4 / 17–20 ms |
| worst frame | 61–67 ms | 20–30 ms |
| app CPU time during the run | 7.35–7.51 s | 6.77–7.12 s |

At lower load (≈3) the new build delivered 978–1,120 frames with a p95 of 6.9–15.5 ms. The
gain comes from fixing the table's row height after measuring it once: a sample of the old
build showed 70 % of table layout time in AppKit's automatic row-height pass. Forcing automatic
heights back on in the new build (`--qa-auto-row-heights`) gives 584–621 frames.

**Redaction** (every log line passes through `Redactor`): 20,000 lines took 0.91 s before and
0.31 s after compiling its regular expressions once, with identical output.

**Idle CPU** with 1,000 paused torrents: 0.23–0.33 CPU-seconds per 2 minutes (old) and
0.25–0.45 (new) — no measurable difference. Idle was already ~0.25 %. The automation timers
that no longer run with default settings remove wakeups by construction, but the saving is below
what this Mac can resolve.

**Launch, memory, quit** (`measure_performance.sh`): new-build window 0.51–0.71 s (empty) and
0.57–0.60 s (1,000 torrents), RSS 150 MB / 143–188 MB, quit 0.66–1.52 s / 0.91–0.92 s. The old
build measured 0.76 s / 0.63 s, 150 MB / 180 MB, 0.64 s / 0.96 s at a much higher load, so no
launch or memory change is claimed.

### Changes

* Table: the row height is measured once and then fixed (and reported back as SwiftUI's
  minimum row height, which SwiftUI re-applies whenever rows reload).
* Row cards: paths cover one screen above and below the visible area and are rebuilt only when
  scrolling leaves that band or the selection, focus, appearance or layout changes — previously
  at least twice per scroll frame. Vertical scrolling no longer re-lays out the header pill.
* Automation: the schedule (1/min), disk-space (30 s), bandwidth-group (3 s) and watched-folder
  (15 s) checks run only while their feature is configured, with timer tolerance so macOS can
  coalesce wakeups; group rebalancing is linear instead of quadratic.
* Inspector: polled values are assigned only when they change, and polling slows to 5 s while
  the window is hidden or covered.
* Store: footer totals are computed without copying every snapshot into an array and are
  assigned only when they change; the refresh interval no longer builds an array of all
  torrents each tick; an unchanged session snapshot no longer re-renders the status bar.
* Launch: file names for search load sequentially at utility priority instead of one task per
  torrent.
* `Redactor` regular expressions are compiled once.
* QA harness: `scroll-bench` holds off App Nap (a background-launched app is throttled after
  about a minute, which made earlier scroll numbers from `measure_performance.sh` pessimistic);
  dev scripts only stop copies under `build/`, never `/Applications/Torrentia.app`.

### Known limits

* Fast scrolling is still main-thread bound: ~7 CPU-seconds for the 8-second stress scroll, now
  dominated by SwiftUI creating and updating row views.
* The status bar re-renders whenever any session counter changes (roughly once a second while
  the DHT is active). Cheap, but not split per field.
* RSS date parsing creates formatters per item, and regex rules compile per item. Both run only
  when feeds refresh and were not changed.
* Streaming playback reads every file's status once a second to show one file's progress.

## Reproducing

```bash
./script/build_and_run.sh --no-build   # or a Release build first
script/measure_performance.sh [--library 1000] [--fixture-dir DIR]
# A/B switches (QA mode only): --qa-auto-row-heights, --qa-no-table-chrome
```

Raw results go to `build/perf/results.json`. Apps are launched in the background and driven only
through QA notifications; the script never types or clicks, and each scenario uses its own state
directory.
