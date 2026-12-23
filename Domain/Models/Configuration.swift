import Foundation

/// Protocol-encryption preference. Encryption obscures BitTorrent traffic from simple
/// traffic shaping; it does not make anyone anonymous.
public enum EncryptionPolicy: String, Sendable, Codable, CaseIterable, Identifiable {
    case preferred, required, disabled
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .preferred: String(localized: "Prefer encrypted connections")
        case .required: String(localized: "Require encryption")
        case .disabled: String(localized: "Allow unencrypted only")
        }
    }
}

public enum ProxyKind: String, Sendable, Codable, CaseIterable, Identifiable {
    case none, socks4, socks5, http
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .none: String(localized: "None")
        case .socks4: "SOCKS4"
        case .socks5: "SOCKS5"
        case .http: "HTTP(S)"
        }
    }
}

public struct ProxyConfiguration: Sendable, Codable, Hashable {
    public var kind: ProxyKind = .none
    public var host: String = ""
    public var port: Int = 1080
    public var username: String = ""
    /// Whether a password is stored in the Keychain for this proxy. The password itself
    /// never appears in settings files.
    public var usesAuthentication: Bool = false
    public var proxyPeerConnections: Bool = true
    public var proxyTrackerConnections: Bool = true
    public var resolveHostnamesThroughProxy: Bool = true
    public init() {}

    public var isValid: Bool {
        kind == .none || (!host.trimmingCharacters(in: .whitespaces).isEmpty && (1...65535).contains(port))
    }
}

public enum DiskBackend: String, Sendable, Codable, CaseIterable, Identifiable {
    case pread, mmap
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .pread: String(localized: "Buffered reads and writes (lower memory)")
        case .mmap: String(localized: "Memory-mapped files")
        }
    }
}

/// Everything the engine needs to configure a libtorrent session.
public struct EngineConfiguration: Sendable, Codable, Hashable {
    // Network
    public var listenPort: Int = 0          // 0 → choose a random port on first launch
    public var randomizePortOnLaunch: Bool = false
    public var enableTCP: Bool = true
    public var enableUTP: Bool = true
    public var enableIPv4: Bool = true
    public var enableIPv6: Bool = true
    public var enableDHT: Bool = true
    public var enablePEX: Bool = true
    /// Local Peer Discovery and router port mapping use the local network; they stay off
    /// until the user opts in so macOS only asks for Local Network access when it's needed.
    public var enableLSD: Bool = false
    public var enableUPnP: Bool = false
    public var enableNATPMP: Bool = false
    public var encryption: EncryptionPolicy = .preferred
    public var proxy: ProxyConfiguration = ProxyConfiguration()
    public var bindInterface: String? = nil
    public var vpnOnlyMode: Bool = false
    public var anonymousMode: Bool = false
    /// An address to give trackers instead of the one they see (empty or nil = theirs).
    /// Optional so settings saved before 2.5 still decode.
    public var announceIP: String? = nil
    public var dhtBootstrapNodes: String = "dht.libtorrent.org:25401,router.bittorrent.com:6881,dht.transmissionbt.com:6881,router.utorrent.com:6881"
    public var defaultTrackers: [String] = []

    // Bandwidth (bytes per second, 0 = unlimited)
    public var downloadLimit: Int = 0
    public var uploadLimit: Int = 0
    public var alternativeDownloadLimit: Int = 1_000_000
    public var alternativeUploadLimit: Int = 250_000
    public var alternativeSpeedsEnabled: Bool = false
    /// Apply speed limits to peers on the local network too (libtorrent exempts them by default).
    public var limitLocalPeers: Bool = true

    // Peers
    public var maxConnections: Int = 300
    public var maxConnectionsPerTorrent: Int = 60
    public var uploadSlots: Int = 16
    public var uploadSlotsPerTorrent: Int = 4

    // Queue
    public var maxActiveDownloads: Int = 3
    public var maxActiveSeeds: Int = 5
    public var maxActiveTorrents: Int = 10
    public var dontCountSlowTorrents: Bool = true
    public var slowTorrentDownloadRate: Int = 2048
    public var slowTorrentUploadRate: Int = 2048

    // Disk
    public var diskBackend: DiskBackend = .pread
    public var maxQueuedDiskMiB: Int = 16
    public var preallocateFiles: Bool = false
    public var diskThreads: Int = 4
    public var hashingThreads: Int = 2

    // Testing / advanced
    /// Allows several peers from one IP (needed for local multi-session fixtures).
    public var allowMultipleConnectionsPerIP: Bool = false
    /// When true, disables libtorrent's SSRF mitigation for localhost tracker fixtures.
    public var localFixtureMode: Bool = false

    public init() {}

    public var effectiveDownloadLimit: Int { alternativeSpeedsEnabled ? alternativeDownloadLimit : downloadLimit }
    public var effectiveUploadLimit: Int { alternativeSpeedsEnabled ? alternativeUploadLimit : uploadLimit }

    /// Validates user-entered values and returns human-readable problems.
    public func validationProblems() -> [String] {
        var problems: [String] = []
        if listenPort != 0 && !(1024...65535).contains(listenPort) {
            problems.append(String(localized: "The incoming port must be between 1024 and 65535."))
        }
        if !enableTCP && !enableUTP { problems.append(String(localized: "Enable at least one of TCP or µTP.")) }
        if !enableIPv4 && !enableIPv6 { problems.append(String(localized: "Enable at least one of IPv4 or IPv6.")) }
        if !proxy.isValid { problems.append(String(localized: "Enter a proxy host and a port between 1 and 65535.")) }
        if vpnOnlyMode && (bindInterface ?? "").isEmpty {
            problems.append(String(localized: "Choose a network interface for VPN-only mode."))
        }
        if let ip = announceIP?.trimmingCharacters(in: .whitespaces), !ip.isEmpty, !Self.isIPAddress(ip) {
            problems.append(String(localized: "The address announced to trackers must be an IPv4 or IPv6 address."))
        }
        if [downloadLimit, uploadLimit, alternativeDownloadLimit, alternativeUploadLimit].contains(where: { $0 < 0 }) {
            problems.append(String(localized: "Speed limits can’t be negative."))
        }
        if maxActiveDownloads < 1 || maxActiveTorrents < 1 {
            problems.append(String(localized: "Allow at least one active torrent."))
        }
        return problems
    }

    public static func isIPAddress(_ text: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return inet_pton(AF_INET, text, &v4) == 1 || inet_pton(AF_INET6, text, &v6) == 1
    }

    /// Random port in the IANA dynamic range, avoiding ports commonly throttled for BitTorrent.
    public static func randomPort<G: RandomNumberGenerator>(using generator: inout G) -> Int {
        Int.random(in: 49_152...65_000, using: &generator)
    }
}

/// Options chosen in the Add Torrent sheet.
public struct AddTorrentOptions: Sendable, Hashable {
    public enum StartMode: String, Sendable, Codable, CaseIterable, Identifiable {
        case start, paused, sequential
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .start: String(localized: "Start normally")
            case .paused: String(localized: "Add paused")
            case .sequential: String(localized: "Download in order")
            }
        }
    }

    public var savePath: String
    public var startMode: StartMode = .start
    public var filePriorities: [FilePriority]? = nil
    public var labelIDs: [UUID] = []
    public var groupID: UUID? = nil
    public var skipHashCheck: Bool = false
    public var extraTrackers: [String] = []
    public var downloadLimit: Int = 0
    public var uploadLimit: Int = 0
    public var sourceDescription: String? = nil

    public init(savePath: String) { self.savePath = savePath }
}
