import Foundation
import TorrentEngineBridge
import TorrentiaDomain
import TorrentiaPersistence

public enum EngineError: Error, Sendable, Equatable, LocalizedError {
    case notRunning
    case duplicate(existing: TorrentID)
    case invalidTorrent(String)
    case invalidMagnet(String)
    case notFound
    case cancelled
    case io(String)
    case failed(String)

    init(_ error: Error) {
        let ns = error as NSError
        guard ns.domain == TEBErrorDomain, let code = TEBErrorCode(rawValue: ns.code) else {
            self = .failed(ns.localizedDescription)
            return
        }
        switch code {
        case .duplicateTorrent:
            if let raw = ns.userInfo["torrentID"] as? String, let id = TorrentID(raw) { self = .duplicate(existing: id) }
            else { self = .failed(ns.localizedDescription) }
        case .invalidTorrent: self = .invalidTorrent(ns.localizedDescription)
        case .invalidMagnet: self = .invalidMagnet(ns.localizedDescription)
        case .torrentNotFound: self = .notFound
        case .sessionStopped: self = .notRunning
        case .cancelled: self = .cancelled
        case .IO: self = .io(ns.localizedDescription)
        default: self = .failed(ns.localizedDescription)
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notRunning: String(localized: "The transfer engine isn’t running.")
        case .duplicate: String(localized: "This torrent is already in your library.")
        case .invalidTorrent(let m): String(localized: "The torrent couldn’t be read: \(m)")
        case .invalidMagnet(let m): String(localized: "The magnet link couldn’t be read: \(m)")
        case .notFound: String(localized: "The torrent is no longer in your library.")
        case .cancelled: String(localized: "Cancelled.")
        case .io(let m): m
        case .failed(let m): m
        }
    }
}

/// Events published by the engine. Status updates carry only torrents that changed.
public enum EngineEvent: Sendable {
    case statuses([TorrentSnapshot])
    case added(TorrentID)
    case removed(TorrentID)
    case metadataReceived(TorrentID)
    case finished(TorrentID)
    case fileCompleted(TorrentID, fileIndex: Int)
    case storageMoved(TorrentID, path: String)
    case storageMoveFailed(TorrentID, message: String)
    case fileError(TorrentID, message: String, path: String?, code: Int)
    case torrentError(TorrentID, message: String)
    case resumeRejected(TorrentID, message: String)
    case trackerProblem(TorrentID, url: String, message: String, isWarning: Bool)
    case fileRenamed(TorrentID, index: Int, name: String)
    case fileRenameFailed(TorrentID, index: Int, message: String)
    case hashFailed(TorrentID, piece: Int)
    case session(SessionSnapshot)
    case listen(ListenStatus)
    case performanceWarning(String)
    case sessionError(String)
}

/// Where a new torrent comes from.
public enum AddSource: Sendable {
    case torrentFile(Data)
    case magnet(String)
}

public struct EngineStartReport: Sendable {
    public var restoredCount: Int
    /// Torrents whose saved state couldn't be restored. Their files were preserved.
    public var failures: [(id: TorrentID, message: String)]
    public var recoveries: [RecoveryEvent]
    public var listenPort: Int
}
