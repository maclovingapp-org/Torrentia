# Updates (Sparkle 2)

Torrentia embeds Sparkle **2.10.0** (Swift Package, exact version) and updates from
**macloving.app**, where it is released.

## What is configured

| Build setting (Config/Base.xcconfig) | Info.plist key | Value |
| --- | --- | --- |
| `TORRENTIA_UPDATE_FEED_URL` | `TorrentiaUpdateFeedURL` | `https://macloving.app/api/v1/apps/torrentia/appcast.xml` |
| `TORRENTIA_UPDATE_PUBLIC_ED_KEY` | `SUPublicEDKey` | Torrentia's Sparkle public key |
| — | `SUEnableAutomaticChecks` | `false` (the user opts in, Settings › Updates) |
| — | `SUEnableInstallerLauncherService` | `true` (required for a sandboxed app) |
| — | `SURequireSignedFeed` | `false` (Macloving's appcast isn't signed; every update archive is) |

`UpdateController` starts Sparkle only when both values are present and the feed is `https://`.
The beta channel (Settings › Updates › Channel) offers releases tagged `vX.Y.Z-beta.N`.

The sandboxed app talks to Sparkle's installer through the
`com.apple.security.temporary-exception.mach-lookup.global-name` entitlement
(`<bundle id>-spks` and `-spki`), as Sparkle's sandboxing guide requires.

## Keys

Releases are signed with an EdDSA private key held by the maintainer, never in this repository;
the appcast carries each update's signature.
**Never change `SUPublicEDKey`**: shipped copies only accept updates signed with this key.

Build numbers (`CFBundleVersion`, which Sparkle compares) are issued by Macloving at release time,
not taken from `Config/Version.xcconfig`.

## What is tested

`Tests/TorrentiaIntegrationTests/SparkleAppcastTests.swift` runs Sparkle's real updater against
a local appcast served on 127.0.0.1 with a throwaway Ed25519 key generated at test time:

* a newer signed release is discovered, and beta-channel items stay hidden on the stable channel;
* the beta channel offers the beta item when allowed;
* an up-to-date build gets "no update";
* build-number comparison is numeric.

Download, extraction and installation are not exercised by the tests.
