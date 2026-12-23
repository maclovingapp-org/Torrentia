import Foundation

/// User-facing file priority. Raw values match libtorrent's download_priority_t.
public enum FilePriority: Int, Sendable, Codable, CaseIterable, Comparable, Identifiable {
    case skip = 0
    case low = 1
    case normal = 4
    case high = 7

    public var id: Int { rawValue }

    /// Maps any libtorrent priority (0…7) onto the four user-facing levels.
    public init(engineValue: Int) {
        switch engineValue {
        case ...0: self = .skip
        case 1...3: self = .low
        case 4...5: self = .normal
        default: self = .high
        }
    }

    public var isWanted: Bool { self != .skip }

    public var displayName: String {
        switch self {
        case .skip: String(localized: "Don’t Download")
        case .low: String(localized: "Low")
        case .normal: String(localized: "Normal")
        case .high: String(localized: "High")
        }
    }

    public var symbolName: String {
        switch self {
        case .skip: "xmark.circle"
        case .low: "arrow.down.circle"
        case .normal: "circle"
        case .high: "arrow.up.circle.fill"
        }
    }

    public static func < (lhs: FilePriority, rhs: FilePriority) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Per-file flags as recorded in the torrent metadata.
public struct FileAttributes: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let padFile = FileAttributes(rawValue: 1 << 0)
    public static let hidden = FileAttributes(rawValue: 1 << 1)
    public static let executable = FileAttributes(rawValue: 1 << 2)
    public static let symlink = FileAttributes(rawValue: 1 << 3)
}

/// A file described by torrent metadata (before or after adding).
public struct TorrentFileInfo: Sendable, Hashable, Codable, Identifiable {
    public var index: Int
    /// Path relative to the save path, as libtorrent will write it ("/"-separated).
    public var path: String
    /// Path exactly as found in the metadata, before any sanitising, for security review.
    public var rawPath: String
    public var size: Int64
    public var attributes: FileAttributes
    public var symlinkTarget: String?

    public var id: Int { index }

    public init(index: Int, path: String, rawPath: String? = nil, size: Int64,
                attributes: FileAttributes = [], symlinkTarget: String? = nil) {
        self.index = index
        self.path = path
        self.rawPath = rawPath ?? path
        self.size = size
        self.attributes = attributes
        self.symlinkTarget = symlinkTarget
    }

    public var name: String { (path as NSString).lastPathComponent }
    public var fileExtension: String { (name as NSString).pathExtension.lowercased() }
}

/// Parsed metadata of a torrent, available before the torrent is added.
public struct TorrentMetadata: Sendable, Hashable {
    public var name: String
    public var infoHashes: InfoHashes
    public var files: [TorrentFileInfo]
    public var totalSize: Int64
    public var pieceLength: Int
    public var numPieces: Int
    public var comment: String?
    public var creator: String?
    public var creationDate: Date?
    public var isPrivate: Bool
    public var trackers: [TrackerEntry]
    public var webSeeds: [String]
    /// The raw, bencoded `.torrent` bytes (or info dictionary for magnet-derived metadata).
    public var torrentData: Data?

    public init(name: String, infoHashes: InfoHashes, files: [TorrentFileInfo], totalSize: Int64,
                pieceLength: Int, numPieces: Int, comment: String? = nil, creator: String? = nil,
                creationDate: Date? = nil, isPrivate: Bool = false, trackers: [TrackerEntry] = [],
                webSeeds: [String] = [], torrentData: Data? = nil) {
        self.name = name; self.infoHashes = infoHashes; self.files = files; self.totalSize = totalSize
        self.pieceLength = pieceLength; self.numPieces = numPieces; self.comment = comment
        self.creator = creator; self.creationDate = creationDate; self.isPrivate = isPrivate
        self.trackers = trackers; self.webSeeds = webSeeds; self.torrentData = torrentData
    }

    public var protocolVersion: ProtocolVersion { infoHashes.protocolVersion }
    public var visibleFiles: [TorrentFileInfo] { files.filter { !$0.attributes.contains(.padFile) } }
}

public struct TrackerEntry: Sendable, Hashable, Codable {
    public var url: String
    public var tier: Int
    public init(url: String, tier: Int) { self.url = url; self.tier = tier }
}

/// Live per-file status for the Files inspector.
public struct FileStatus: Sendable, Equatable, Identifiable {
    public var index: Int
    public var path: String
    public var size: Int64
    public var downloaded: Int64
    public var priority: FilePriority
    /// Mean availability of the file's pieces among connected peers (nil if unknown).
    public var availability: Double?
    public var attributes: FileAttributes
    public var firstPiece: Int
    public var lastPiece: Int

    public var id: Int { index }
    public var progress: Double { size > 0 ? min(1, Double(downloaded) / Double(size)) : 1 }
    public var isComplete: Bool { downloaded >= size }
    public var name: String { (path as NSString).lastPathComponent }

    public init(index: Int, path: String, size: Int64, downloaded: Int64, priority: FilePriority,
                availability: Double? = nil, attributes: FileAttributes = [], firstPiece: Int = 0, lastPiece: Int = 0) {
        self.index = index; self.path = path; self.size = size; self.downloaded = downloaded
        self.priority = priority; self.availability = availability; self.attributes = attributes
        self.firstPiece = firstPiece; self.lastPiece = lastPiece
    }
}

public struct PeerSnapshot: Sendable, Equatable, Identifiable {
    public enum Transport: String, Sendable { case tcp = "TCP", utp = "µTP", other = "—" }
    public enum Source: String, Sendable { case tracker, dht, pex, lsd, resumeData, incoming, manual }

    public var endpoint: String
    public var client: String
    public var transport: Transport
    public var isEncrypted: Bool
    public var isIncoming: Bool
    public var isSeed: Bool
    public var progress: Double
    public var downloadRate: Int64
    public var uploadRate: Int64
    public var totalDownloaded: Int64
    public var totalUploaded: Int64
    public var sources: Set<Source>
    public var flags: String            // compact flag string, e.g. "D U E P"
    public var flagDescriptions: [String]
    public var countryCode: String?

    public var id: String { endpoint }

    public init(endpoint: String, client: String, transport: Transport, isEncrypted: Bool, isIncoming: Bool,
                isSeed: Bool, progress: Double, downloadRate: Int64, uploadRate: Int64,
                totalDownloaded: Int64 = 0, totalUploaded: Int64 = 0, sources: Set<Source> = [],
                flags: String = "", flagDescriptions: [String] = [], countryCode: String? = nil) {
        self.endpoint = endpoint; self.client = client; self.transport = transport
        self.isEncrypted = isEncrypted; self.isIncoming = isIncoming; self.isSeed = isSeed
        self.progress = progress; self.downloadRate = downloadRate; self.uploadRate = uploadRate
        self.totalDownloaded = totalDownloaded; self.totalUploaded = totalUploaded; self.sources = sources
        self.flags = flags; self.flagDescriptions = flagDescriptions; self.countryCode = countryCode
    }
}

public struct TrackerStatus: Sendable, Equatable, Identifiable {
    public enum State: String, Sendable { case working, updating, notContacted, error, disabled }
    public var url: String
    public var tier: Int
    public var state: State
    public var message: String?
    public var lastAnnounce: Date?
    public var nextAnnounce: Date?
    public var lastScrape: Date?
    public var seeders: Int?
    public var leechers: Int?
    public var downloads: Int?
    public var source: String

    public var id: String { "\(tier)|\(url)" }
    public var host: String { URL(string: url)?.host() ?? url }

    public init(url: String, tier: Int, state: State, message: String? = nil, lastAnnounce: Date? = nil,
                nextAnnounce: Date? = nil, lastScrape: Date? = nil, seeders: Int? = nil, leechers: Int? = nil,
                downloads: Int? = nil, source: String = "torrent") {
        self.url = url; self.tier = tier; self.state = state; self.message = message
        self.lastAnnounce = lastAnnounce; self.nextAnnounce = nextAnnounce; self.lastScrape = lastScrape
        self.seeders = seeders; self.leechers = leechers; self.downloads = downloads; self.source = source
    }
}

/// Compact piece map. One byte per piece keeps a 100k-piece torrent at 100 KB.
public struct PieceMap: Sendable, Equatable {
    public enum State: UInt8, Sendable {
        case missing = 0
        case downloading = 1
        case have = 2
        case unavailable = 3   // missing and no connected peer has it
    }

    public var states: [UInt8]
    public var availability: [UInt8]   // peers having each piece, clipped to 255
    public var wanted: [Bool]
    public var pieceLength: Int

    public init(states: [UInt8], availability: [UInt8] = [], wanted: [Bool] = [], pieceLength: Int = 0) {
        self.states = states; self.availability = availability; self.wanted = wanted; self.pieceLength = pieceLength
    }

    public var count: Int { states.count }
    public func state(at index: Int) -> State { State(rawValue: states[index]) ?? .missing }
    public var haveCount: Int { states.reduce(0) { $0 + ($1 == State.have.rawValue ? 1 : 0) } }
}

public enum FileDetailUnavailable: Error, Sendable { case noMetadata, torrentNotFound }
