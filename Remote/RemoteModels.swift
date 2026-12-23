import Foundation
import TorrentiaDomain

// MARK: - Commands and data source

/// A state-changing action requested through the web remote, already validated.
public enum RemoteCommand: Sendable, Equatable {
    case start([TorrentID])
    case pause([TorrentID])
    case remove([TorrentID], deleteData: Bool)
    case addMagnet(String)
    case addTorrentURL(URL)
    case addTorrentFile(Data)

    /// Stable name used in audit events ("command.<name>").
    public var auditName: String {
        switch self {
        case .start: "start"
        case .pause: "pause"
        case .remove: "remove"
        case .addMagnet, .addTorrentURL, .addTorrentFile: "add"
        }
    }
}

/// What the app exposes to the remote. Implementations must be safe to call from any task.
public protocol RemoteControlDataSource: Sendable {
    func remoteTorrents() async -> [TorrentSnapshot]
    func remoteSession() async -> SessionSnapshot
    func remoteDetail(_ id: TorrentID) async -> RemoteTorrentDetail?
    func remotePerform(_ command: RemoteCommand) async throws
}

/// Detail view of one torrent as shown to remote clients. Local paths are reduced to their
/// last component and tracker URLs to their host, so passkeys and the user's directory
/// layout never leave the Mac.
public struct RemoteTorrentDetail: Sendable, Codable, Equatable {
    public struct File: Sendable, Codable, Equatable {
        public var name: String
        public var size: Int64
        public var progress: Double

        public init(name: String, size: Int64, progress: Double) {
            self.name = name
            self.size = size
            self.progress = min(1, max(0, progress.isFinite ? progress : 0))
        }
    }

    public struct Tracker: Sendable, Codable, Equatable {
        public var host: String
        public var status: String

        /// Accepts a full announce URL and keeps only its host.
        public init(url: String, status: String) {
            host = RemoteTorrentDetail.trackerHost(url)
            self.status = status
        }
    }

    public var id: String
    public var name: String
    public var state: String
    public var progress: Double
    public var size: Int64
    public var downloaded: Int64
    public var uploaded: Int64
    public var downloadRate: Int64
    public var uploadRate: Int64
    /// nil when the ratio is infinite (uploaded without downloading).
    public var ratio: Double?
    public var eta: Double?
    public var peersCount: Int
    public var seedsCount: Int
    public var savePath: String
    public var addedDate: Date
    public var completedDate: Date?
    public var error: String?
    public var files: [File]
    public var trackers: [Tracker]

    public init(snapshot: TorrentSnapshot, files: [File] = [], trackers: [Tracker] = []) {
        id = snapshot.id.rawValue
        name = snapshot.name
        state = snapshot.activity.rawValue
        progress = min(1, max(0, snapshot.progress.isFinite ? snapshot.progress : 0))
        size = snapshot.wantedBytes
        downloaded = snapshot.allTimeDownloaded
        uploaded = snapshot.allTimeUploaded
        downloadRate = snapshot.downloadRate
        uploadRate = snapshot.uploadRate
        ratio = snapshot.ratio.isFinite ? snapshot.ratio : nil
        eta = snapshot.eta.flatMap { $0.isFinite ? $0.rounded() : nil }
        peersCount = snapshot.connectedPeers
        seedsCount = snapshot.connectedSeeds
        savePath = Self.redactedSavePath(snapshot.savePath)
        addedDate = snapshot.addedDate
        completedDate = snapshot.completedDate
        error = snapshot.errorMessage.map(Self.redactMessage)
        self.files = files
        self.trackers = trackers
    }

    /// Convenience for the app: builds files and trackers from the engine's status types.
    public init(snapshot: TorrentSnapshot, fileStatuses: [FileStatus], trackerStatuses: [TrackerStatus]) {
        self.init(
            snapshot: snapshot,
            files: fileStatuses.filter { !$0.attributes.contains(.padFile) }
                .map { File(name: $0.name, size: $0.size, progress: $0.progress) },
            trackers: trackerStatuses.map { Tracker(url: $0.url, status: $0.state.rawValue) }
        )
    }

    static func redactedSavePath(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last == "/" ? "" : last
    }

    static func trackerHost(_ url: String) -> String {
        if let host = URL(string: url)?.host(), !host.isEmpty { return host }
        return "‹unknown›"
    }

    static func redactMessage(_ message: String) -> String {
        String(Redactor(maskIPAddresses: false).redact(message).prefix(500))
    }
}

// MARK: - Auditing

public struct RemoteAuditEvent: Sendable, Equatable {
    public var date: Date
    /// Dotted event name, e.g. "login.success" or "request.rejected.host". See `RemoteAuditEvent.Name`.
    public var event: String
    public var remoteAddress: String
    /// Already redacted; never contains passwords, tokens, cookies or pairing codes.
    public var detail: String
    public var succeeded: Bool

    public init(date: Date, event: String, remoteAddress: String, detail: String, succeeded: Bool) {
        self.date = date
        self.event = event
        self.remoteAddress = remoteAddress
        self.detail = detail
        self.succeeded = succeeded
    }

    /// Every event name the server emits.
    public enum Name {
        public static let loginSuccess = "login.success"
        public static let loginFailure = "login.failure"
        public static let pairingRedeemed = "pairing.redeemed"
        public static let pairingFailure = "pairing.failure"
        public static let logout = "logout"
        public static let rejectedHost = "request.rejected.host"
        public static let rejectedOrigin = "request.rejected.origin"
        public static let rejectedCSRF = "request.rejected.csrf"
        public static let rejectedIP = "request.rejected.ip"
        public static let rejectedAuth = "request.rejected.auth"
        public static let rejectedHeader = "request.rejected.header"
        public static let rejectedCredentialsInURL = "request.rejected.credentials-in-url"
        public static let rejectedMalformed = "request.rejected.malformed"
        public static let rejectedCapacity = "request.rejected.capacity"
        public static let throttled = "request.throttled"
        public static let serverStarted = "server.started"
        public static let serverStopped = "server.stopped"
        /// Prefix for command events: "command.start", "command.pause", "command.remove", "command.add".
        public static let commandPrefix = "command."
    }
}

public protocol RemoteAuditSink: Sendable {
    func record(_ event: RemoteAuditEvent) async
}

// MARK: - Credentials

public struct PairingCode: Sendable, Equatable {
    public var code: String
    public var expires: Date

    public init(code: String, expires: Date) {
        self.code = code
        self.expires = expires
    }
}

public struct RemoteSession: Sendable, Equatable, Identifiable {
    public var id: UUID
    /// Bearer secret carried in the session cookie. Never log it; `activeSessions()` blanks it.
    public var token: String
    public var csrfToken: String
    public var created: Date
    public var expires: Date
    public var lastSeen: Date
    public var remoteAddress: String
    public var userAgent: String?

    public init(id: UUID, token: String, csrfToken: String, created: Date, expires: Date, lastSeen: Date,
                remoteAddress: String, userAgent: String?) {
        self.id = id
        self.token = token
        self.csrfToken = csrfToken
        self.created = created
        self.expires = expires
        self.lastSeen = lastSeen
        self.remoteAddress = remoteAddress
        self.userAgent = userAgent
    }
}

// MARK: - Server status

public struct RemoteServerStatus: Sendable, Equatable {
    public var isRunning: Bool
    public var boundPort: Int
    /// Addresses a browser can use, e.g. "http://127.0.0.1:47821".
    public var urls: [String]
    public var usesTLS: Bool
    public var allowsLAN: Bool
    public var lastError: String?

    public init(isRunning: Bool = false, boundPort: Int = 0, urls: [String] = [], usesTLS: Bool = false,
                allowsLAN: Bool = false, lastError: String? = nil) {
        self.isRunning = isRunning
        self.boundPort = boundPort
        self.urls = urls
        self.usesTLS = usesTLS
        self.allowsLAN = allowsLAN
        self.lastError = lastError
    }

    public static let stopped = RemoteServerStatus()
}

public enum RemoteServerError: Error, Sendable, Equatable, LocalizedError {
    case disabled
    case tlsRequiredForLAN
    case invalidConfiguration([String])
    case bindFailed(String)

    public var errorDescription: String? {
        switch self {
        case .disabled:
            String(localized: "Remote access is turned off.")
        case .tlsRequiredForLAN:
            String(localized: "Access from other devices requires a TLS certificate.")
        case .invalidConfiguration(let problems):
            problems.joined(separator: " ")
        case .bindFailed(let reason):
            String(localized: "The remote server couldn’t listen on its port: \(reason)")
        }
    }
}
