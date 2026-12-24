# Building and running

## Requirements

| Tool | Version used | Notes |
| --- | --- | --- |
| macOS | 26 or later | deployment target 26.0, Apple silicon (arm64) |
| Xcode | 26.x | Swift 6 language mode, strict concurrency |
| XcodeGen | 2.4x | generates `Torrentia.xcodeproj` from `project.yml` |
| CMake, Ninja | any recent | only needed to build libtorrent once |

### Signing

By default builds are signed ad hoc (`CODE_SIGN_IDENTITY = -`) with the App Sandbox and its four
entitlements, and the hardened runtime off: its library validation requires the app and its
embedded frameworks to share a Team ID, which ad-hoc signatures don't have.

To sign with your own certificate, copy `Config/Signing.local.xcconfig.example` to
`Config/Signing.local.xcconfig` (git-ignored) and fill in your team ID (YOURTEAMID). `Base.xcconfig` picks it up
automatically. With a stable identity:

* the hardened runtime is on (`TORRENTIA_HARDENED_RUNTIME = YES`);
* macOS remembers permissions across rebuilds: Accessibility for the UI-test runner, the
  firewall's incoming-connections choice, and Keychain access;
* entitlements are unchanged (Release still injects no `get-task-allow`).

An **Apple Development** certificate is enough for running on your own Macs. Distributing to
others needs a **Developer ID Application** certificate plus notarization
(see ExternalPrerequisites.md); Gatekeeper rejects Apple Development
builds on other Macs.

## One-time: native dependencies

```bash
script/build_dependencies.sh
```

Downloads and verifies (SHA-256, `Vendor/checksums`) Boost 1.92.0 headers, OpenSSL 3.5.10 and
libtorrent-rasterbar **2.1.3** (tag `v2.1.3`, commit `87b77c039e98200e0e7625ddc5bdc55b44c7f2c1`),
then builds static arm64 libraries into `Vendor/out/`. A stamp file makes re-runs no-ops; delete
`Vendor/out` to force a rebuild. Takes 5–15 minutes on first run.

## Build and run

```bash
./script/build_and_run.sh            # Release build, stop any running copy, launch
./script/build_and_run.sh --debug    # Debug configuration
./script/build_and_run.sh --logs     # launch, then stream the app's unified log
./script/build_and_run.sh --telemetry  # sample CPU/RSS for 60 s into build/telemetry.csv
./script/build_and_run.sh --verify   # launch and check it is a live, foreground app
./script/build_and_run.sh --no-build -- --skip-onboarding   # pass arguments to the app
```

The script regenerates the project when `project.yml` changes, builds into
`build/DerivedData` (deterministic path), stops a running Torrentia gracefully (SIGTERM, then
SIGKILL after 15 s), and launches the fresh bundle with `/usr/bin/open -n`.



## Xcode

`xcodegen generate` then open `Torrentia.xcodeproj`. Schemes:

| Scheme | Purpose |
| --- | --- |
| Torrentia | the app |
| TorrentiaUnit | fast unit tests (Domain, Persistence, Remote) |
| TorrentiaIntegration | real libtorrent sessions on loopback, Remote API, Sparkle appcast |
| TorrentiaUI | XCUITest workflows |

## Release build for distribution

See Versioning.md. `script/release.sh current` rebuilds `dist/Torrentia.app`
for the current version and installs it as `/Applications/Torrentia.app`; `script/release.sh patch|minor|major|x.y.z` bumps first.

## Launch arguments (testing and QA only)

| Argument | Effect |
| --- | --- |
| `--uitest` | separate state directory `Torrentia-UITest` |
| `--state-name NAME` | separate state directory `Torrentia-NAME` |
| `--reset-state` | delete that state directory first |
| `--skip-onboarding` | mark onboarding as completed |
| `--allow-local-fixtures` | allow plain-HTTP torrent/feed URLs on 127.0.0.1 and loopback-friendly engine settings |
| `--fixture-library N` | populate N synthetic rows (performance testing; nothing is downloaded) |
| `--qa-reduce-transparency`, `--qa-increase-contrast`, `--qa-reduce-motion` | in-app stand-ins for system accessibility display settings, for screenshots |
| `-NSForceRightToLeftWritingDirection YES -AppleTextDirection YES` | AppKit's standard right-to-left simulation (`launch_qa --qa-rtl` passes these) |
| `--qa-mode …` | enables the QA automation hooks used by `script/qa_session.sh` |

None of these change system settings.
