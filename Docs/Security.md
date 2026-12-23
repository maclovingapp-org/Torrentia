# Sandbox, entitlements, permissions and security model

## Entitlements (complete list)

| Entitlement | Why |
| --- | --- |
| `com.apple.security.app-sandbox` | App Sandbox |
| `com.apple.security.network.client` | outgoing peer, tracker, DHT, RSS and update connections |
| `com.apple.security.network.server` | incoming peer connections; the optional web remote |
| `com.apple.security.files.user-selected.read-write` | folders and files the user picks (open panels, drag and drop) |

Torrentia requests nothing else: no Full Disk Access, Accessibility, Screen Recording, camera,
microphone, contacts, calendars, location, photos, Bluetooth, Apple Events/Automation,
administrator rights, system or kernel extensions, VPN configuration, or broad file access.
Verify with:

```bash
codesign -d --entitlements - dist/Torrentia.app
```

## Privacy strings

Only `NSLocalNetworkUsageDescription` is present. macOS shows the Local Network prompt only when
a feature that talks to the local network is actually used (Local Service Discovery, UPnP/NAT-PMP
port mapping, or the web remote with LAN access). None is triggered until the user enables it or
onboarding explains it.

Notifications are requested only after the user turns on a notification in onboarding or
Settings › Notifications.

## Files and folders

The sandbox gives Torrentia its container and nothing else. Every other location is granted by
the user and remembered as a **security-scoped bookmark** (`BookmarkStore`):

* the default download folder (onboarding or Settings › Downloads),
* per-torrent destinations picked in the add sheet,
* watched folders, torrent-creation sources, "Move Data…" targets, and so on.

If no folder was chosen, downloads go to Torrentia's own folder inside its container
(labelled "Torrentia’s own folder (limited)" in the UI). If a bookmark stops resolving (drive
disconnected, folder deleted, access revoked), Torrentia stops that torrent and shows a banner
that says which case it is, with a "Choose Folder…" recovery action, instead of failing silently. Stale bookmarks are refreshed
automatically.

Completion scripts use `NSUserUnixTask` and can only run files the user placed in
`~/Library/Application Scripts/com.macloving.torrentia/` — a folder the sandboxed app can read
but not write. Scripts are off by default. Torrent names and paths are passed as separate
arguments/environment values, never interpolated into a shell command. Downloaded content is
never executed.

## Content inspection

Before adding, the Domain `SecurityInspector` reports, without declaring anything "safe":

* executables, installers, disk images, scripts, macro-capable documents, shortcuts/links,
* double extensions (`movie.mp4.exe`) and right-to-left override characters,
* absolute paths, `..` components, and names invalid on macOS (paths are sanitised and must stay
  inside the destination),
* suspicious sizes (e.g. a "movie" that is a few KB plus an executable),
* private torrents and web seeds.

Flagged torrents open with the findings expanded and start paused when added automatically
(RSS, watched folder).

## Network privacy

* Protocol encryption: preferred by default; can be required or disabled. Encryption hides
  BitTorrent traffic from casual inspection; it does **not** make anyone anonymous.
* Proxy (SOCKS5/HTTP) with optional authentication (password in the Keychain), separately for
  peers and trackers, and host-name resolution through the proxy.
* Bind to a network interface (for example a VPN interface) so traffic stops if it goes away.
  This limits leaks; it is not anonymity either — peers and trackers still see the address in
  use.
* DHT, PEX and Local Service Discovery are individually switchable; libtorrent never uses
  them for private torrents.
* Optional IP blocklist (P2P/DAT/CIDR formats), validated and loaded into libtorrent's IP filter.
* Anonymous mode, port randomisation, UPnP/NAT-PMP toggles.

## Firewall and Network Health

The Network Health window shows the listen port, listening interfaces, mapping status,
incoming-connection evidence and a short test. If macOS's application firewall is on, it
explains how to allow Torrentia in System Settings › Network › Firewall. It never disables the
firewall, runs privileged commands, uses private APIs, or suggests weakening system security.

## Secrets

Proxy passwords, the web remote's password verifier (PBKDF2-SHA256, 310,000 iterations) and its TLS
identity are stored in the login Keychain (`SecretStore`) under a service name unique to each
library (`com.macloving.torrentia.<random id>`). The Keychain is only read while a feature that
needs it is in use: Remote Access sign-in, a proxy with authentication, or LAN TLS. Nothing is
read at launch while those are off; Settings shows whether a password exists from a plain flag.

The Keychain lets only the app that created an item read it silently. A build signed with a
different identity, which includes every rebuild of an ad-hoc–signed development build, makes
macOS ask "Torrentia wants to use your confidential information". Denying is safe: Torrentia
treats the secret as missing and offers to create a new one. Builds signed with the same
Developer ID keep access across updates.

Logs and
diagnostics pass through `Redactor`, which removes tracker passkeys and credentials in URLs,
replaces the home-directory path with `~`, and masks the host part of IP addresses.

## What Torrentia does not do

No telemetry or analytics, no advertising or sponsored search, no torrent search engine, no
crypto mining, no "antivirus" claims.
