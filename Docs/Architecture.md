# Architecture

```
┌──────────────────────── TorrentiaApp (SwiftUI + AppKit, @MainActor) ────────────────────────┐
│ App/        AppModel (@Observable), TorrentStore + per-row TorrentRow, commands, delegate    │
│ Features/   Main window, inspector, add flow, player, RSS, creator, settings, onboarding…     │
│ Views/      shared components, theme                                                          │
└──────────────┬───────────────────────┬──────────────────────────┬────────────────────────────┘
               │ async calls            │ AsyncStream<[EngineEvent]>│
┌──────────────▼─────────────┐  ┌──────▼────────────────┐  ┌──────▼──────────────┐
│ TorrentiaEngine (actor)    │  │ TorrentiaPersistence  │  │ TorrentiaRemote      │
│ TorrentEngine, settings    │  │ atomic files, SQLite, │  │ web remote: NWListener│
│ mapper, queue planner      │  │ bookmarks, Keychain   │  │ + request handler     │
└──────────────┬─────────────┘  └───────────────────────┘  └──────────────────────┘
               │ narrow Objective-C API (NS_SWIFT_SENDABLE value objects)
┌──────────────▼─────────────┐
│ TorrentEngineBridge (ObjC++)│  libtorrent 2.1.3 + OpenSSL 3.5.10, statically linked,
│ TEBSession, conversions     │  only 33 symbols exported (Config/TorrentEngineBridge.exp)
└─────────────────────────────┘
TorrentiaDomain: pure Swift models, formatting, filtering, RSS/episode parsing, security
inspection, validation — no UI, no engine. Used by every module.
```

## Modules

| Module | Kind | Responsibilities |
| --- | --- | --- |
| TorrentiaDomain | framework | `TorrentSnapshot`, `TorrentID`, `InfoHashes`, magnet parsing, settings models, filters/sorting/smart filters, stall detection, bandwidth schedule, automation rules, feed parser, episode parser, security inspector, path sanitising, redaction, formatting |
| TorrentiaPersistence | framework | `AtomicFileStore`, `JSONDocument`, `ResumeDataStore`, `LibraryDatabase` (SQLite, WAL), `BookmarkStore` (security-scoped bookmarks), `SecretStore` (Keychain), `BoundedLog` |
| TorrentEngineBridge | framework (ObjC++) | owns the libtorrent `session`, alert pump thread, conversion of alerts/status to immutable ObjC value objects, commands |
| TorrentiaEngine | framework | `TorrentEngine` actor: lifecycle, add/remove, resume-data accounting, settings mapping, streaming priorities, queue moves |
| TorrentiaRemote | framework | optional web remote: HTTP parsing, host/origin policy, auth, CSRF, throttling, audit, embedded web UI |
| TorrentiaApp | app | everything the user sees |

## Concurrency

* Swift 6 language mode with complete strict concurrency, no `@preconcurrency` escapes on
  project code.
* libtorrent runs on its own threads. The bridge's pump thread waits on alerts, converts them to
  immutable `TEB*` objects (`NS_SWIFT_SENDABLE`) and yields batches into an `AsyncStream`.
* `TorrentEngine` is an actor; the app consumes its event stream in one task and applies
  batches on the main actor.
* UI state is `@Observable` on the main actor. Each torrent row is its own observable object so a
  status tick only invalidates the rows whose values changed; the list order/filter is
  recomputed only when relevant fields change.
* Refresh cadence adapts: 1 s when the window is visible and something is active, slower when
  idle, hidden or in Low Power Mode.

## Data flow for adding a torrent

1. Input (file, magnet, HTTPS URL, drag, Dock, Services, watched folder, RSS) →
   `AddTorrentController`.
2. Metadata is parsed by libtorrent in the bridge (never by hand), duplicates are detected by
   info hash (v1 and v2), the Domain `SecurityInspector` produces findings.
3. The add sheet shows files, priorities, destination/free space and findings. Unattended adds
   of flagged content start paused.
4. `TorrentEngine.add` → bridge `async_add_torrent`; resume data is saved when libtorrent reports
   the torrent added.

## Termination

`applicationShouldTerminate` cancels the first request, flushes resume data for every torrent
(with per-torrent accounting and a watchdog), stops the session (bounded tracker "stopped"
announces), then terminates. SIGTERM is handled the same way (used by `build_and_run.sh`).
