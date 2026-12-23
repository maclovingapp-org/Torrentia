<p align="center">
  <a href="https://macloving.app/apps/torrentia"><img src="Docs/icon.png" width="128" height="128" alt="Torrentia app icon"></a>
</p>

<h1 align="center">Torrentia for Mac</h1>

<p align="center"><strong>A native, private BitTorrent client for your Mac.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: BSD-3-Clause" src="https://img.shields.io/badge/License-BSD--3--Clause-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/torrentia"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/torrentia">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

Download and share torrents knowing what's inside before anything is added, and without giving up your bandwidth or battery.

<!-- screenshot: Docs/screenshot-light.png and Docs/screenshot-dark.png go here once they exist -->

## What it does

Torrentia is a BitTorrent client built for the Mac on the libtorrent engine. It opens magnet links and .torrent files, and runs in the App Sandbox with access only to the folders you pick.

It's for people who download or share with BitTorrent and want a tidy, honest app, with no ads and no built-in torrent search.

Use it to:

- Avoid adding a torrent that hides a program behind a video's name
- Leave enough bandwidth for everything else you're doing
- Pick up new episodes from a feed without checking by hand
- Share your own files with other people

## Features

- **Checks what you add:** Flags executables, double extensions and path tricks before a torrent is added.
- **Choose your files:** Pick what to download, set priorities, and catch torrents you already have.
- **Preview while downloading:** Play audio and video early, with buffering that names the pieces it's waiting for.
- **Speed and schedules:** Global and per-torrent limits, alternative speeds on a schedule, queueing and seeding goals.
- **Kind to your Mac:** Pauses on low disk space or battery, and takes Low Power Mode and heat into account.
- **RSS automation:** Rules with quality, size and episode filters, plus dry runs and history.
- **Create torrents:** Make v1, v2 or hybrid torrents with trackers, web seeds and private flags.
- **Network Health:** Shows your listen port, router mapping and incoming connections, and explains what's in the way.

## Install

1. [Download Torrentia](https://macloving.app/download/torrentia) from macloving.app.
2. Open the disk image and drag Torrentia to Applications.
3. Open it. Torrentia checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon

### Permissions

| Permission | Why |
| --- | --- |
| Local Network | Only when a feature needs it: finding peers on your network, mapping a port on your router, or Remote Access. |
| Notifications | Only if you turn on a notification in onboarding or Settings. |

## Privacy

- **Network:** Connects to the peers and trackers of your torrents, including through DHT and peer exchange. Also fetches the RSS feeds, torrent links and blocklists you add, and checks macloving.app for updates.
- **Your data:** Your torrents, settings and history are stored on your Mac, and downloads go only to folders you pick. Passwords are kept in your Keychain, and logs mask addresses and tracker passkeys. No analytics.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### Does Torrentia make me anonymous?

No. Peers and trackers can see your IP address. You can use a proxy, or tie traffic to a VPN interface so it stops if the VPN drops.

### Can I control it from my phone?

Yes, through the optional web Remote Access. It's off by default and stays on this Mac until you allow your local network. The web page then requires TLS; a separate switch allows plain HTTP for Transmission apps.

### Does it tell me a file is safe?

No. It points out what looks risky but never calls anything safe. Flagged torrents added automatically start paused.

## Build from source

You need Xcode 27 or later. You also need CMake. The first step builds Torrentia's libraries, which takes a while.

```bash
git clone https://github.com/maclovingapp-org/Torrentia.git
cd Torrentia
./script/build_dependencies.sh
open Torrentia.xcodeproj
```

Pick the **Torrentia** scheme, choose your own team under Signing & Capabilities, and press Run.

[Docs/DEVELOPMENT.md](Docs/DEVELOPMENT.md) explains how the code is laid out and tested.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/Torrentia/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [BrowserPick](https://github.com/maclovingapp-org/BrowserPick): The right browser for every link.
- [Clonewell](https://github.com/maclovingapp-org/Clonewell): Keeps a complete, verified copy of your Mac on another disk, up to date on a schedule and simple to restore.
- [Crossmount](https://github.com/maclovingapp-org/Crossmount): Read and write Windows and Linux disks on your Mac, right in Finder.
- [Edgehop](https://github.com/maclovingapp-org/Edgehop): Use one keyboard and mouse for your Mac and the PC beside it, moving the pointer across the shared screen edge.

See [all apps](https://macloving.app/apps).

## License

Torrentia is released under the [BSD-3-Clause license](LICENSE). Third-party parts keep their own licenses.

The Macloving and Torrentia names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
