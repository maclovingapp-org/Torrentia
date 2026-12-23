# Troubleshooting

**Build fails with "libtorrent is not built" / missing `Vendor/out`.**
Run `script/build_dependencies.sh`. If a download checksum fails, check your network/proxy; the
script never skips verification.

**Link errors or crashes inside libtorrent after changing build flags.**
The bridge's preprocessor definitions (`Config/Bridge.xcconfig`) must match the CMake options
in `build_dependencies.sh` (ABI version, I2P, WebTorrent, OpenSSL). Rebuild both.

**`xcodebuild test` reports "test runner hung/timed out before establishing connection".**
The test infrastructure is overloaded (typically other builds or test runs on the same Mac).
Rerun when the machine is idle. The integration bundle can also be run directly:
`xcrun xctest build/DerivedData/Build/Products/Debug/TorrentiaIntegrationTests.xctest`.

**No incoming connections.** Open Window › Network Health. Common causes: router without
UPnP/NAT-PMP, CGNAT, the macOS firewall blocking incoming connections for Torrentia (allow it in
System Settings › Network › Firewall), a VPN without port forwarding. Downloads still work using
outgoing connections.

**"Torrentia can’t write to the download folder" / "no longer has permission to use …".** The
folder was moved, renamed, or access was revoked. Use the banner's "Choose Folder…" action (or
Settings › Downloads) to grant it again; nothing is deleted. If the drive is disconnected, the
banner says so — reconnect it and resume.

**Downloads land in "Torrentia’s own folder (limited)".** No download folder was chosen. Choose
one in Settings › Downloads. Existing torrents can be moved with Torrent › Move Data….

**Remote Access page won't load from another device.** LAN access must be enabled (it requires
TLS — use `https://`), the device must be in an allowed network, and macOS must have granted
Local Network access. There is intentionally no Internet (WAN) mode.

**A preview stays on "Waiting for pieces …".** The pieces it names haven't arrived yet; the
player asks for them first but they still come from peers at the swarm's speed.

**Recovered/corrupt state banner after launch.** A state file failed validation; the damaged
copy is in `…/Application Support/Torrentia/Corrupt/` and the last known good version was
restored. See [Persistence.md](Persistence.md).

**Collecting diagnostics.** File › Export Diagnostics… writes a redacted report (settings summary,
engine and network state, recent log). Review it before sharing.
