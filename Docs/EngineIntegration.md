# libtorrent integration

## Pinned versions

| Component | Version | Source |
| --- | --- | --- |
| libtorrent-rasterbar | 2.1.3, tag `v2.1.3`, commit `87b77c039e98200e0e7625ddc5bdc55b44c7f2c1` | github.com/arvidn/libtorrent (git clone of the tag, commit verified) |
| OpenSSL | 3.5.10 (LTS) | openssl.org tarball, SHA-256 in `Vendor/checksums` |
| Boost | 1.92.0 (headers + Boost.System header-only) | archives.boost.io, SHA-256 in `Vendor/checksums` |

`script/build_dependencies.sh` is the only place these versions are set. The app reads the engine
version from Info.plist (`TorrentiaEngineVersion`) and the commit from `AppVersion.engineCommit`;
a unit test checks the commit is a 40-character hash.

## Build configuration

libtorrent is built with CMake as a static library: `-Ddeprecated-functions=OFF`
(`TORRENT_ABI_VERSION=100`), `-Dwebtorrent=OFF`, `-Di2p=OFF`, OpenSSL for TLS, SHA-1/SHA-256 via
libcrypto. The bridge compiles with the same preprocessor definitions (see
`Config/Bridge.xcconfig`) — mismatches silently change struct layouts, so they must be kept in
sync with the CMake options.

OpenSSL and libtorrent are linked only into `TorrentEngineBridge.framework`, whose exported
symbols are restricted to the Objective-C classes (`Config/TorrentEngineBridge.exp`) so the
statically linked OpenSSL never collides with system libraries.

## Bridge surface

The public headers (`EngineBridge/TorrentEngineBridge.h`, `TEBSession.h`, `TEBTypes.h`) are the
whole API; `EngineBridge/Internal/` is project-only. `TEBSession` covers lifecycle, add/remove,
commands, queries and the settings pack (as `NSDictionary<NSString*, id>`); `TEBTorrentFactory`
parses metadata and magnets and creates torrents; `TEBCertificateFactory` makes the self-signed
identity for the LAN web remote. Everything else is an immutable value class
(`TEBTorrentStatus`, `TEBTorrentMetadata`, `TEBFileEntry`, `TEBFileStatus`, `TEBPeer`,
`TEBTracker`, `TEBEvent`, `TEBAddTorrentParams`, `TEBCreateTorrentOptions`/`Result`, …).
C++ types never cross into Swift.

Key behaviours:

* **Alerts**: a dedicated thread calls `wait_for_alert`/`pop_alerts`, converts each alert to a
  `TEBEvent`, and hands batches to a block. `post_torrent_updates` is used for incremental status
  (`state_update_alert`), so only changed torrents cost anything.
* **Resume data** is requested with `only_if_modified`; `save_resume_data_failed_alert` with
  `resume_data_not_modified` counts as done. The Swift actor tracks outstanding requests per
  torrent so shutdown waits for exactly the right number of responses.
* **Removal** never deletes data inside libtorrent. The app moves files to the Trash itself after
  libtorrent has closed them, so "remove with data" is recoverable.
* **Torrent creation** uses `create_torrent` + `set_piece_hashes` on a background thread with a
  progress callback; cancellation throws from the callback.
* **Streaming preview** sets piece deadlines ahead of the player's read position and reads
  finished pieces through `AVAssetResourceLoader`, reporting exactly which pieces it waits for.
* **Local peers** are rate limited too (peer class filter) when "Apply limits to peers on the
  local network" is on (default).

## Settings mapping

`EngineSettingsMapper` translates the user-facing `EngineConfiguration` into libtorrent
`settings_pack` names. The peer ID prefix is `-TA<major><minor><patch>0-` and the user agent
`Torrentia/x.y.z libtorrent/2.1.3`. `localFixtureMode` (tests, `--allow-local-fixtures`) disables
SSRF mitigation and shortens reconnect timers so loopback swarms work; it is never on for users.

## Updating libtorrent

1. Change `LT_VERSION`, `LT_TAG`, `LT_COMMIT` in `script/build_dependencies.sh` and bump the
   stamp revision.
2. Update `TorrentiaEngineVersion` (Info.plist build setting) and `AppVersion.engineCommit`.
3. Rebuild dependencies, run all integration tests, regenerate `THIRD_PARTY_NOTICES.md`
   (`script/generate_notices.sh`).
