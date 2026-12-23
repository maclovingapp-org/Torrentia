import Foundation
import TorrentiaDomain

/// One row of `GET /api/torrents`.
struct RemoteTorrentSummary: Encodable, Equatable {
    var id: String
    var name: String
    var state: String
    var progress: Double
    var size: Int64
    var downloadRate: Int64
    var uploadRate: Int64
    var eta: Double?
    /// nil when infinite.
    var ratio: Double?
    var peers: Int
    var addedDate: Date
    var error: String?

    init(_ snapshot: TorrentSnapshot) {
        id = snapshot.id.rawValue
        name = snapshot.name
        state = snapshot.activity.rawValue
        progress = min(1, max(0, snapshot.progress.isFinite ? snapshot.progress : 0))
        size = snapshot.wantedBytes
        downloadRate = snapshot.downloadRate
        uploadRate = snapshot.uploadRate
        eta = snapshot.eta.flatMap { $0.isFinite ? $0.rounded() : nil }
        ratio = snapshot.ratio.isFinite ? snapshot.ratio : nil
        peers = snapshot.connectedPeers
        addedDate = snapshot.addedDate
        error = snapshot.errorMessage.map(RemoteTorrentDetail.redactMessage)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, state, progress, size, downloadRate, uploadRate, eta, ratio, peers, addedDate, error
    }

    // Explicit so optional fields are sent as JSON null rather than omitted.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(state, forKey: .state)
        try container.encode(progress, forKey: .progress)
        try container.encode(size, forKey: .size)
        try container.encode(downloadRate, forKey: .downloadRate)
        try container.encode(uploadRate, forKey: .uploadRate)
        try container.encode(eta, forKey: .eta)
        try container.encode(ratio, forKey: .ratio)
        try container.encode(peers, forKey: .peers)
        try container.encode(addedDate, forKey: .addedDate)
        try container.encode(error, forKey: .error)
    }
}

/// `GET /api/stats`.
struct RemoteStats: Encodable, Equatable {
    struct Counts: Encodable, Equatable {
        var total = 0
        var downloading = 0
        var seeding = 0
        var paused = 0
        var queued = 0
        var checking = 0
        var error = 0
        var other = 0
    }

    var downloadRate: Int64
    var uploadRate: Int64
    var sessionDownloaded: Int64
    var sessionUploaded: Int64
    var totalSize: Int64
    var dhtNodes: Int
    var connectedPeers: Int
    var isPaused: Bool
    var torrents: Counts

    init(session: SessionSnapshot, torrents: [TorrentSnapshot]) {
        // Payload only, the same numbers the app shows.
        downloadRate = session.payloadDownloadRate
        uploadRate = session.payloadUploadRate
        sessionDownloaded = session.sessionDownloaded
        sessionUploaded = session.sessionUploaded
        totalSize = torrents.reduce(0) { $0 + $1.wantedBytes }
        dhtNodes = session.dhtNodes
        connectedPeers = session.connectedPeers
        isPaused = session.isPaused
        var counts = Counts()
        counts.total = torrents.count
        for torrent in torrents {
            switch torrent.activity {
            case .downloading, .downloadingMetadata: counts.downloading += 1
            case .seeding, .finished: counts.seeding += 1
            case .paused: counts.paused += 1
            case .queued: counts.queued += 1
            case .checkingFiles, .checkingResumeData: counts.checking += 1
            case .error: counts.error += 1
            case .movingStorage: counts.other += 1
            }
        }
        self.torrents = counts
    }
}

struct LoginBody: Decodable {
    var password: String
}

struct PairBody: Decodable {
    var code: String
}

struct IDsBody: Decodable {
    var ids: [String]
    var deleteData: Bool?
    var confirm: String?
}

struct AddBody: Decodable {
    var magnet: String?
    var url: String?
    var torrentBase64: String?
}

struct SessionInfo: Encodable {
    var csrfToken: String
    var expires: Date
}
