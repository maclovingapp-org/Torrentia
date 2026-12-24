import Foundation
import TorrentiaDomain

/// Translates Torrentia's `EngineConfiguration` into libtorrent setting names.
///
/// Keeping this a pure function makes the mapping unit-testable and keeps libtorrent's
/// vocabulary out of the rest of the app.
public enum EngineSettingsMapper {
    /// Torrentia's own client identity. We never impersonate another client.
    public static let peerIDPrefix = "TA"

    public static func settings(for c: EngineConfiguration, listenPort: Int, appVersion: SemanticVersion,
                                proxyPassword: String?) -> [String: any Sendable] {
        var s: [String: any Sendable] = [:]

        // Listening
        let port = max(0, listenPort)
        var interfaces: [String] = []
        if let bound = c.bindInterface, !bound.isEmpty {
            interfaces.append("\(bound):\(port)")
        } else {
            if c.enableIPv4 { interfaces.append("0.0.0.0:\(port)") }
            if c.enableIPv6 { interfaces.append("[::]:\(port)") }
        }
        s["listen_interfaces"] = interfaces.joined(separator: ",")
        s["outgoing_interfaces"] = c.bindInterface ?? ""
        s["enable_incoming_tcp"] = c.enableTCP
        s["enable_outgoing_tcp"] = c.enableTCP
        s["enable_incoming_utp"] = c.enableUTP
        s["enable_outgoing_utp"] = c.enableUTP
        s["listen_system_port_fallback"] = true

        // Discovery
        s["enable_dht"] = c.enableDHT
        s["enable_lsd"] = c.enableLSD
        s["enable_upnp"] = c.enableUPnP
        s["enable_natpmp"] = c.enableNATPMP
        s["dht_bootstrap_nodes"] = c.dhtBootstrapNodes
        s["upnp_ignore_nonrouters"] = true

        // Encryption. 0 = forced, 1 = enabled, 2 = disabled; levels 1 plaintext, 2 rc4, 3 both.
        switch c.encryption {
        case .preferred:
            s["out_enc_policy"] = 1; s["in_enc_policy"] = 1; s["allowed_enc_level"] = 3; s["prefer_rc4"] = true
        case .required:
            s["out_enc_policy"] = 0; s["in_enc_policy"] = 0; s["allowed_enc_level"] = 3; s["prefer_rc4"] = true
        case .disabled:
            s["out_enc_policy"] = 2; s["in_enc_policy"] = 2; s["allowed_enc_level"] = 1; s["prefer_rc4"] = false
        }

        // Proxy. 0 none, 1 socks4, 2 socks5, 3 socks5 with password, 4 http, 5 http with password.
        let p = c.proxy
        let hasPassword = p.usesAuthentication && !(proxyPassword ?? "").isEmpty
        switch p.kind {
        case .none: s["proxy_type"] = 0
        case .socks4: s["proxy_type"] = 1
        case .socks5: s["proxy_type"] = hasPassword ? 3 : 2
        case .http: s["proxy_type"] = hasPassword ? 5 : 4
        }
        s["proxy_hostname"] = p.kind == .none ? "" : p.host
        s["proxy_port"] = p.kind == .none ? 0 : p.port
        s["proxy_username"] = p.usesAuthentication ? p.username : ""
        s["proxy_password"] = hasPassword ? (proxyPassword ?? "") : ""
        s["proxy_hostnames"] = p.resolveHostnamesThroughProxy
        s["proxy_peer_connections"] = p.proxyPeerConnections
        s["proxy_tracker_connections"] = p.proxyTrackerConnections

        // Bandwidth (0 = unlimited)
        s["download_rate_limit"] = max(0, c.effectiveDownloadLimit)
        s["upload_rate_limit"] = max(0, c.effectiveUploadLimit)

        // Peers
        s["connections_limit"] = max(10, c.maxConnections)
        s["unchoke_slots_limit"] = c.uploadSlots <= 0 ? -1 : c.uploadSlots
        s["allow_multiple_connections_per_ip"] = c.allowMultipleConnectionsPerIP

        // Queue
        s["active_downloads"] = max(1, c.maxActiveDownloads)
        s["active_seeds"] = max(0, c.maxActiveSeeds)
        s["active_limit"] = max(1, c.maxActiveTorrents)
        s["dont_count_slow_torrents"] = c.dontCountSlowTorrents
        s["inactive_down_rate"] = max(0, c.slowTorrentDownloadRate)
        s["inactive_up_rate"] = max(0, c.slowTorrentUploadRate)
        s["auto_manage_startup"] = 60

        // Disk: conservative defaults for 8 GB Macs.
        s["max_queued_disk_bytes"] = max(1, c.maxQueuedDiskMiB) * 1_048_576
        s["aio_threads"] = max(1, c.diskThreads)
        s["hashing_threads"] = max(1, c.hashingThreads)
        s["file_pool_size"] = 200
        s["piece_extent_affinity"] = true
        s["checking_mem_usage"] = 256        // 16 KiB blocks → 4 MiB while checking

        // Identity
        s["user_agent"] = "Torrentia/\(appVersion.major).\(appVersion.minor).\(appVersion.patch) libtorrent/2.1.3"
        s["handshake_client_version"] = "Torrentia \(appVersion.major).\(appVersion.minor).\(appVersion.patch)"
        s["peer_fingerprint"] = peerFingerprint(appVersion)
        s["anonymous_mode"] = c.anonymousMode
        let announce = c.announceIP?.trimmingCharacters(in: .whitespaces) ?? ""
        s["announce_ip"] = EngineConfiguration.isIPAddress(announce) ? announce : ""

        // Hardening
        s["validate_https_trackers"] = true
        s["ssrf_mitigation"] = !c.localFixtureMode
        s["allow_idna"] = false
        s["no_connect_privileged_ports"] = false
        s["announce_to_all_tiers"] = false
        s["announce_to_all_trackers"] = false
        s["enable_ip_notifier"] = true
        if c.localFixtureMode {
            // Local fixtures reconnect to the same few peers constantly; libtorrent's 60 s
            // reconnect back-off would otherwise dominate test time.
            s["min_reconnect_time"] = 1
        }
        return s
    }

    /// Azureus-style peer-ID prefix, e.g. "-TA1000-". Version digits use 0-9 then A-Z.
    public static func peerFingerprint(_ v: SemanticVersion) -> String {
        func digit(_ n: Int) -> Character {
            let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            return alphabet[min(max(n, 0), alphabet.count - 1)]
        }
        return "-\(peerIDPrefix)\(digit(v.major))\(digit(v.minor))\(digit(v.patch))0-"
    }
}
