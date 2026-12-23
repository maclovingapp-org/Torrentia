import Foundation

/// The engine's activity state for a torrent, normalised from libtorrent's state machine
/// plus its paused / auto-managed flags.
public enum TorrentActivity: String, Sendable, Codable, CaseIterable {
    case checkingResumeData
    case checkingFiles
    case downloadingMetadata
    case downloading
    case finished          // all wanted files complete, not all pieces (partial selection)
    case seeding
    case paused            // paused by the user
    case queued            // paused by the queue (auto-managed, waiting for a slot)
    case movingStorage
    case error

    public var isChecking: Bool { self == .checkingFiles || self == .checkingResumeData }
    public var isDownloadingLike: Bool { self == .downloading || self == .downloadingMetadata }
    public var isComplete: Bool { self == .finished || self == .seeding }
}

/// An immutable snapshot of one torrent's status, produced by the engine and safe to
/// hand across concurrency domains. Equality is used for incremental row updates.
public struct TorrentSnapshot: Sendable, Equatable, Identifiable {
    public var id: TorrentID
    public var infoHashes: InfoHashes
    public var name: String
    public var activity: TorrentActivity
    public var errorMessage: String?

    /// Progress over the wanted pieces, 0…1.
    public var progress: Double
    /// Bytes of wanted data (what the user selected).
    public var wantedBytes: Int64
    /// Bytes of wanted data already verified.
    public var wantedDoneBytes: Int64
    /// Total size of every file in the torrent, selected or not.
    public var totalBytes: Int64
    public var doneBytes: Int64

    public var downloadRate: Int64
    public var uploadRate: Int64
    public var allTimeDownloaded: Int64
    public var allTimeUploaded: Int64
    public var sessionDownloaded: Int64
    public var sessionUploaded: Int64
    public var failedBytes: Int64
    public var redundantBytes: Int64

    public var connectedPeers: Int
    public var connectedSeeds: Int
    public var swarmSeeds: Int?      // from tracker scrape, nil when unknown
    public var swarmLeechers: Int?
    public var distributedCopies: Double?

    public var addedDate: Date
    public var completedDate: Date?
    public var lastDownloadDate: Date?
    public var lastUploadDate: Date?
    public var activeDuration: TimeInterval
    public var seedingDuration: TimeInterval
    public var finishedDuration: TimeInterval

    public var savePath: String
    public var queuePosition: Int     // -1 when not in the download queue (seeding/finished)
    public var isAutoManaged: Bool
    public var isPaused: Bool
    public var isSequential: Bool
    public var isForceStarted: Bool { !isAutoManaged && !isPaused }
    public var hasMetadata: Bool
    public var isPrivate: Bool
    public var hasIncomingConnections: Bool

    public var downloadLimit: Int     // bytes/s; 0 = unlimited
    public var uploadLimit: Int
    public var maxConnections: Int    // 0 = unlimited / session default
    public var maxUploads: Int

    public var currentTracker: String?
    public var numPieces: Int
    public var pieceLength: Int

    public init(
        id: TorrentID, infoHashes: InfoHashes, name: String, activity: TorrentActivity,
        errorMessage: String? = nil, progress: Double = 0, wantedBytes: Int64 = 0,
        wantedDoneBytes: Int64 = 0, totalBytes: Int64 = 0, doneBytes: Int64 = 0,
        downloadRate: Int64 = 0, uploadRate: Int64 = 0, allTimeDownloaded: Int64 = 0,
        allTimeUploaded: Int64 = 0, sessionDownloaded: Int64 = 0, sessionUploaded: Int64 = 0,
        failedBytes: Int64 = 0, redundantBytes: Int64 = 0, connectedPeers: Int = 0,
        connectedSeeds: Int = 0, swarmSeeds: Int? = nil, swarmLeechers: Int? = nil,
        distributedCopies: Double? = nil, addedDate: Date = Date(timeIntervalSince1970: 0),
        completedDate: Date? = nil, lastDownloadDate: Date? = nil, lastUploadDate: Date? = nil,
        activeDuration: TimeInterval = 0, seedingDuration: TimeInterval = 0,
        finishedDuration: TimeInterval = 0, savePath: String = "", queuePosition: Int = -1,
        isAutoManaged: Bool = true, isPaused: Bool = false, isSequential: Bool = false,
        hasMetadata: Bool = true, isPrivate: Bool = false, hasIncomingConnections: Bool = false,
        downloadLimit: Int = 0, uploadLimit: Int = 0, maxConnections: Int = 0, maxUploads: Int = 0,
        currentTracker: String? = nil, numPieces: Int = 0, pieceLength: Int = 0
    ) {
        self.id = id; self.infoHashes = infoHashes; self.name = name; self.activity = activity
        self.errorMessage = errorMessage; self.progress = progress; self.wantedBytes = wantedBytes
        self.wantedDoneBytes = wantedDoneBytes; self.totalBytes = totalBytes; self.doneBytes = doneBytes
        self.downloadRate = downloadRate; self.uploadRate = uploadRate
        self.allTimeDownloaded = allTimeDownloaded; self.allTimeUploaded = allTimeUploaded
        self.sessionDownloaded = sessionDownloaded; self.sessionUploaded = sessionUploaded
        self.failedBytes = failedBytes; self.redundantBytes = redundantBytes
        self.connectedPeers = connectedPeers; self.connectedSeeds = connectedSeeds
        self.swarmSeeds = swarmSeeds; self.swarmLeechers = swarmLeechers
        self.distributedCopies = distributedCopies; self.addedDate = addedDate
        self.completedDate = completedDate; self.lastDownloadDate = lastDownloadDate
        self.lastUploadDate = lastUploadDate; self.activeDuration = activeDuration
        self.seedingDuration = seedingDuration; self.finishedDuration = finishedDuration
        self.savePath = savePath; self.queuePosition = queuePosition; self.isAutoManaged = isAutoManaged
        self.isPaused = isPaused; self.isSequential = isSequential; self.hasMetadata = hasMetadata
        self.isPrivate = isPrivate; self.hasIncomingConnections = hasIncomingConnections
        self.downloadLimit = downloadLimit; self.uploadLimit = uploadLimit
        self.maxConnections = maxConnections; self.maxUploads = maxUploads
        self.currentTracker = currentTracker; self.numPieces = numPieces; self.pieceLength = pieceLength
    }

    // MARK: Derived values

    public var remainingBytes: Int64 { max(0, wantedBytes - wantedDoneBytes) }

    /// Share ratio using the same convention as most clients: uploaded divided by the larger
    /// of downloaded and completed bytes, so a seeded-from-disk torrent does not show infinity.
    public var ratio: Double {
        let denominator = max(allTimeDownloaded, wantedDoneBytes)
        guard denominator > 0 else { return allTimeUploaded > 0 ? .infinity : 0 }
        return Double(allTimeUploaded) / Double(denominator)
    }

    /// Estimated time remaining for the wanted data, nil when unknown or not downloading.
    public var eta: TimeInterval? {
        guard activity.isDownloadingLike, downloadRate > 0, remainingBytes > 0 else { return nil }
        return Double(remainingBytes) / Double(downloadRate)
    }

    public var wastedBytes: Int64 { failedBytes + redundantBytes }

    public var protocolVersion: ProtocolVersion { infoHashes.protocolVersion }

    public var isActive: Bool {
        downloadRate > 0 || uploadRate > 0 || activity.isChecking || activity == .downloadingMetadata
    }

    public var trackerHost: String? {
        guard let currentTracker, let url = URL(string: currentTracker) else { return nil }
        return url.host()
    }
}

/// Aggregate figures for the whole session.
public struct SessionSnapshot: Sendable, Equatable {
    public var downloadRate: Int64 = 0
    public var uploadRate: Int64 = 0
    public var payloadDownloadRate: Int64 = 0
    public var payloadUploadRate: Int64 = 0
    public var sessionDownloaded: Int64 = 0
    public var sessionUploaded: Int64 = 0
    public var dhtNodes: Int = 0
    public var isDHTEnabled: Bool = false
    public var listenPort: Int = 0
    public var isListening: Bool = false
    public var hasIncomingConnections: Bool = false
    public var connectedPeers: Int = 0
    public var diskQueuedBytes: Int64 = 0
    public var isPaused: Bool = false

    public init() {}
}

/// Health of the incoming-connection path, derived from engine alerts.
public struct ListenStatus: Sendable, Equatable {
    public enum MappingState: Sendable, Equatable {
        case disabled
        case pending
        case mapped(externalPort: Int, transport: String)
        case failed(String)
    }

    public var listenPort: Int = 0
    public var listeningEndpoints: [String] = []
    public var listenErrors: [String] = []
    public var upnp: MappingState = .disabled
    public var natpmp: MappingState = .disabled
    public var externalAddress: String?
    public var incomingConnectionsObserved: Int = 0

    public init() {}
}
