# Working on Torrentia

## Quick start

```bash
brew install xcodegen cmake ninja   # if not already installed
script/build_dependencies.sh        # once: builds libtorrent, OpenSSL, Boost headers (pinned, checksummed)
./script/build_and_run.sh           # builds Release and launches Torrentia
```

Tests:

```bash
xcodebuild test -project Torrentia.xcodeproj -scheme TorrentiaUnit -destination 'platform=macOS,arch=arm64'
xcodebuild test -project Torrentia.xcodeproj -scheme TorrentiaIntegration -destination 'platform=macOS,arch=arm64'
xcodebuild test -project Torrentia.xcodeproj -scheme TorrentiaUI -destination 'platform=macOS,arch=arm64'
```

Release build into `dist/`, installed to `/Applications`: `script/release.sh current` (or `patch|minor|major|x.y.z` to bump).

## Project layout

```
App/            app entry point, AppModel, commands, delegate, Info.plist, entitlements
Features/       main window, inspector, add flow, player, RSS, creator, settings, onboarding, …
Views/          shared SwiftUI components and theme
Domain/         TorrentiaDomain — models, parsing, filtering, policies, security inspection
Engine/         TorrentiaEngine — the TorrentEngine actor over the bridge
EngineBridge/   TorrentEngineBridge — Objective-C++ bridge to libtorrent
Persistence/    TorrentiaPersistence — atomic files, SQLite, bookmarks, Keychain, logs
Remote/         TorrentiaRemote — optional web remote
Resources/      icon (Icon Composer), assets, String Catalog
Tests/          unit, integration (real engines on loopback) and UI tests
Config/         xcconfigs, version, exported symbols
script/         build_and_run, build_dependencies, release, QA helpers
Docs/           documentation (below)
Vendor/         pinned dependency checksums; sources and builds are git-ignored
```

## Documentation

| Topic | |
| --- | --- |
| Building and running, launch arguments | [Docs/Building.md](Building.md) |
| Architecture and concurrency | [Docs/Architecture.md](Architecture.md) |
| libtorrent integration and pinned versions | [Docs/EngineIntegration.md](EngineIntegration.md) |
| Sandbox, entitlements, permissions, security model | [Docs/Security.md](Security.md) |
| Remote Access threat model | [Docs/RemoteAccess.md](RemoteAccess.md) |
| Persistence and recovery | [Docs/Persistence.md](Persistence.md) |
| Updates (Sparkle) configuration | [Docs/Updates.md](Updates.md) |
| Versioning and releases | Docs/Versioning.md |
| Testing, fixture swarm, visual QA | Docs/Testing.md |
| Performance measurements | [Docs/Performance.md](Performance.md) |
| External prerequisites | Docs/ExternalPrerequisites.md |
| Troubleshooting | [Docs/Troubleshooting.md](Troubleshooting.md) |
| Licenses | [LICENSE](../LICENSE), [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) |

## Licenses

Torrentia's own code is under the license in [LICENSE](../LICENSE). It links libtorrent (BSD-3-Clause),
OpenSSL (Apache-2.0), Boost (BSL-1.0) and Sparkle (MIT); full texts are in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) and inside the app (Help › Third-Party Notices).

Use BitTorrent for content you have the right to share.
