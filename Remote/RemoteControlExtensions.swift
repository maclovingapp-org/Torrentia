import Foundation
import TorrentiaDomain

// MARK: - Richer remote control (Transmission protocol and the full browser remote)

/// What a remote client may change on one or more torrents. Every field is optional:
/// nil leaves that setting as it is.
public struct RemoteTorrentChanges: Sendable, Equatable {
    public var downloadLimit: Int?          // bytes/s, 0 = none
    public var uploadLimit: Int?
    public var priority: BandwidthPriority?
    public var ignoresGlobalLimits: Bool?
    /// Some(nil) means "use the global seeding limits".
    public var seedingLimits: SeedingLimits??
    public var labels: [String]?
    public var sequential: Bool?
    public var peerLimit: Int?
    public var filePriorities: [Int: FilePriority]?
    public var trackers: [TrackerEntry]?
    public var groupName: String??
    public init() {}
    public var isEmpty: Bool { self == RemoteTorrentChanges() }
}

/// Global settings a remote client may read and change. nil fields are left unchanged.
public struct RemoteSessionSettings: Sendable, Equatable {
    public var downloadFolder: String?
    public var incompleteFolder: String?
    public var incompleteFolderEnabled: Bool?
    public var partSuffix: Bool?
    public var startAddedTorrents: Bool?
    public var trashTorrentFiles: Bool?
    public var downloadLimit: Int?            // bytes/s, 0 = none
    public var uploadLimit: Int?
    public var alternativeDownloadLimit: Int?
    public var alternativeUploadLimit: Int?
    public var alternativeSpeedsEnabled: Bool?
    public var scheduleEnabled: Bool?
    public var maxActiveDownloads: Int?
    public var maxActiveSeeds: Int?
    public var seedRatioLimit: Double??       // Some(nil) = no ratio limit
    public var idleSeedingMinutes: Int??
    public var maxConnections: Int?
    public var maxConnectionsPerTorrent: Int?
    public var listenPort: Int?
    public var randomPortOnLaunch: Bool?
    public var portForwarding: Bool?
    public var dht: Bool?
    public var pex: Bool?
    public var lsd: Bool?
    public var utp: Bool?
    public var encryption: EncryptionPolicy?
    public var blocklistEnabled: Bool?
    public var blocklistURL: String?
    public var blocklistRuleCount: Int?
    public var stalledEnabled: Bool?
    public var stalledMinutes: Int?
    public init() {}
}

public struct RemoteBandwidthGroup: Sendable, Equatable {
    public var name: String
    public var downloadLimit: Int   // bytes/s, 0 = none
    public var uploadLimit: Int
    public init(name: String, downloadLimit: Int, uploadLimit: Int) {
        self.name = name; self.downloadLimit = downloadLimit; self.uploadLimit = uploadLimit
    }
}

/// Everything a remote client can read about a torrent. Heavy parts are filled only when asked.
public struct RemoteTorrentState: Sendable {
    public struct Needs: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let files = Needs(rawValue: 1)
        public static let trackers = Needs(rawValue: 2)
        public static let peers = Needs(rawValue: 4)
        public static let webSeeds = Needs(rawValue: 8)
        public static let metadata = Needs(rawValue: 16)
        public static let pieces = Needs(rawValue: 32)
    }

    public var snapshot: TorrentSnapshot
    public var labels: [String] = []
    public var priority: BandwidthPriority = .normal
    public var ignoresGlobalLimits = false
    public var downloadLimit = 0
    public var uploadLimit = 0
    public var seedingLimits: SeedingLimits?
    public var groupName: String?
    public var magnetLink: String?
    public var comment: String?
    public var creator: String?
    public var creationDate: Date?
    public var files: [FileStatus]?
    public var trackers: [TrackerStatus]?
    public var peers: [PeerSnapshot]?
    public var webSeeds: [String]?
    /// One bit per piece, most significant bit first (Transmission's "pieces" bitfield).
    public var pieceBitfield: Data?

    public init(snapshot: TorrentSnapshot) { self.snapshot = snapshot }
}

/// Totals for the Transmission "session-stats" call.
public struct RemoteStatistics: Sendable, Equatable {
    public var downloaded: Int64
    public var uploaded: Int64
    public var secondsActive: Int64
    public var sessions: Int64
    public var torrentsAdded: Int64
    public init(downloaded: Int64 = 0, uploaded: Int64 = 0, secondsActive: Int64 = 0, sessions: Int64 = 0, torrentsAdded: Int64 = 0) {
        self.downloaded = downloaded; self.uploaded = uploaded; self.secondsActive = secondsActive
        self.sessions = sessions; self.torrentsAdded = torrentsAdded
    }
}

/// A torrent to add from a remote client, with the options it chose.
public struct RemoteAddRequest: Sendable {
    public enum Source: Sendable { case magnet(String), url(URL), torrentFile(Data) }
    public var source: Source
    public var downloadFolder: String?
    public var paused: Bool?
    public var labels: [String] = []
    public var filePriorities: [Int: FilePriority] = [:]
    public var sequential = false
    public init(source: Source) { self.source = source }
}

public struct RemoteAddResult: Sendable, Equatable {
    public var id: TorrentID
    public var name: String
    public var isDuplicate: Bool
    public init(id: TorrentID, name: String, isDuplicate: Bool) { self.id = id; self.name = name; self.isDuplicate = isDuplicate }
}

public struct RemoteActionError: Error, LocalizedError, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The richer operations. Defaults keep older data sources (and test fakes) working: they
/// do nothing and report that the feature isn't available.
public protocol RemoteControlExtendedDataSource: RemoteControlDataSource {
    func remoteStates(_ ids: [TorrentID]?, needs: RemoteTorrentState.Needs) async -> [RemoteTorrentState]
    func remoteChange(_ ids: [TorrentID], _ changes: RemoteTorrentChanges) async throws
    func remoteAction(_ ids: [TorrentID], _ action: RemoteTorrentAction) async throws
    func remoteAdd(_ request: RemoteAddRequest) async throws -> RemoteAddResult
    func remoteSettings() async -> RemoteSessionSettings
    func remoteApplySettings(_ settings: RemoteSessionSettings) async throws
    func remoteStatistics() async -> RemoteStatistics
    func remoteGroups() async -> [RemoteBandwidthGroup]
    func remoteSetGroup(_ group: RemoteBandwidthGroup) async throws
    func remotePortTest(ipv6: Bool) async -> Bool?
    func remoteUpdateBlocklist() async throws -> Int
    func remoteFreeSpace(_ path: String) async -> (free: Int64, total: Int64)?
    var appVersion: String { get }
}

/// Actions on existing torrents beyond start, pause and remove.
public enum RemoteTorrentAction: Sendable, Equatable {
    case startNow
    case verify
    case reannounce
    case move(to: String, moveData: Bool)
    case rename(from: String, to: String)
    case queue(QueueMove)
}
