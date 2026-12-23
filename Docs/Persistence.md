# Persistence and recovery

All state lives in the app container:
`~/Library/Containers/com.macloving.torrentia/Data/Library/Application Support/Torrentia/`
(test runs use `Torrentia-UITest` or `Torrentia-<name>`).

| File | Content | Format |
| --- | --- | --- |
| `settings.json` (+ `.bak`) | all preferences, labels, groups, smart filters | JSON via `AtomicFileStore` |
| `bookmarks.json` (+ `.bak`) | security-scoped bookmarks | JSON via `AtomicFileStore` |
| `Torrents/<id>.resume` (+ `.resume.bak`) | libtorrent resume data per torrent | bencoded, via `ResumeDataStore` |
| `library.db` (+ `.bak`) | per-torrent app metadata (labels, group, …), RSS download history and feed failures, Remote Access audit log, lifetime statistics | SQLite (WAL) via `LibraryDatabase` |
| `Corrupt/` | any file that failed validation, preserved with a timestamp (newest 20 kept) | — |
| `Logs/` | redacted, size-bounded diagnostics log (2 × 1 MB) | text |

## Write safety

`AtomicFileStore` writes to a temporary file in the same directory, `fsync`s it, and atomically
renames it over the old file. Before replacing a file that validated, the previous version is
kept as `<name>.bak` (last known good).

On load an invalid file (unparseable JSON, bencode that libtorrent rejects, SQLite failing
`integrity_check`) is moved to `Corrupt/` and the `.bak` is tried. Every recovery is reported:
the app shows a banner naming what happened and what was restored; nothing is silently
discarded. Torrents whose resume data can't be recovered are listed with their files left
untouched on disk.

SQLite runs in WAL mode; a last-known-good copy is made with the online backup API after
flushes. Settings saves are debounced (400 ms) and flushed at quit.

## Resume data lifecycle

* Requested (debounced) whenever a torrent's persistent state changes — added, metadata
  received, finished, paused/resumed, checked, moved, file renamed, options changed — plus a
  periodic `only_if_modified` pass and a final pass at quit.
* The engine keeps an outstanding-request count per torrent and waits for each response (saved,
  not modified, or failed) at shutdown, with a watchdog so quitting can't hang.
* Removing a torrent deletes its resume files; data files are moved to the Trash only for
  "Remove and Move Data to Trash".

## Tests

Unit tests cover atomic writes, backup fallback, corrupt preservation and name collisions,
SQLite recovery and bookmark persistence. Integration tests relaunch real engines over the same
state directory (restoration of progress) and corrupt a resume file on disk to verify recovery
from the backup.
