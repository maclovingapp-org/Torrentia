import Foundation
import TorrentEngineBridge
import TorrentiaDomain

/// Conversions from bridge value objects into immutable Domain snapshots.
enum BridgeMapping {
    static func snapshot(_ s: TEBTorrentStatus, now: Date = Date()) -> TorrentSnapshot? {
        guard let id = TorrentID(s.torrentID) else { return nil }
        let activity: TorrentActivity
        if s.errorMessage != nil {
            activity = .error
        } else if s.movingStorage {
            activity = .movingStorage
        } else if s.paused {
            activity = s.autoManaged ? .queued : .paused
        } else {
            switch s.state {
            case .checkingFiles: activity = .checkingFiles
            case .checkingResumeData: activity = .checkingResumeData
            case .downloadingMetadata: activity = .downloadingMetadata
            case .downloading: activity = .downloading
            case .finished: activity = .finished
            case .seeding: activity = .seeding
            @unknown default: activity = .downloading
            }
        }
        return TorrentSnapshot(
            id: id,
            infoHashes: InfoHashes(v1: s.infoHashV1, v2: s.infoHashV2),
            name: s.name.isEmpty ? id.short : s.name,
            activity: activity,
            errorMessage: s.errorMessage,
            progress: s.progress,
            wantedBytes: s.totalWanted,
            wantedDoneBytes: s.totalWantedDone,
            totalBytes: s.totalSize,
            doneBytes: s.totalDone,
            // libtorrent's averaged rates decay slowly after a pause; a paused torrent moves nothing.
            // Completed torrents download no payload; don't show the decaying average.
            downloadRate: (s.paused || s.isSeeding || s.isFinished) ? 0 : s.downloadRate,
            uploadRate: s.paused ? 0 : s.uploadRate,
            allTimeDownloaded: s.allTimeDownload,
            allTimeUploaded: s.allTimeUpload,
            sessionDownloaded: s.sessionPayloadDownload,
            sessionUploaded: s.sessionPayloadUpload,
            failedBytes: s.failedBytes,
            redundantBytes: s.redundantBytes,
            connectedPeers: Int(s.numPeers),
            connectedSeeds: Int(s.numSeeds),
            swarmSeeds: s.swarmComplete >= 0 ? Int(s.swarmComplete) : nil,
            swarmLeechers: s.swarmIncomplete >= 0 ? Int(s.swarmIncomplete) : nil,
            distributedCopies: s.distributedCopies >= 0 ? s.distributedCopies : nil,
            addedDate: Date(timeIntervalSince1970: TimeInterval(s.addedTime)),
            // libtorrent also stamps a time when nothing was selected yet, so an unfinished
            // torrent can carry one; it only means something once the wanted files are done.
            completedDate: (s.isSeeding || s.isFinished) && s.completedTime > 0 ? Date(timeIntervalSince1970: TimeInterval(s.completedTime)) : nil,
            // Rounded to whole seconds so snapshots stay equal between refreshes when idle.
            lastDownloadDate: s.secondsSinceDownload >= 0 ? roundedDate(now.addingTimeInterval(-s.secondsSinceDownload)) : nil,
            lastUploadDate: s.secondsSinceUpload >= 0 ? roundedDate(now.addingTimeInterval(-s.secondsSinceUpload)) : nil,
            activeDuration: TimeInterval(s.activeSeconds),
            seedingDuration: TimeInterval(s.seedingSeconds),
            finishedDuration: TimeInterval(s.finishedSeconds),
            savePath: s.savePath,
            queuePosition: Int(s.queuePosition),
            isAutoManaged: s.autoManaged,
            isPaused: s.paused,
            isSequential: s.sequential,
            hasMetadata: s.hasMetadata,
            isPrivate: s.isPrivate,
            hasIncomingConnections: s.hasIncoming,
            downloadLimit: max(0, Int(s.downloadLimit)),
            uploadLimit: max(0, Int(s.uploadLimit)),
            maxConnections: max(0, Int(s.connectionsLimit)),
            maxUploads: max(0, Int(s.uploadsLimit)),
            currentTracker: s.currentTracker,
            numPieces: Int(s.numPieces),
            pieceLength: Int(s.pieceLength))
    }

    static func roundedDate(_ d: Date) -> Date {
        Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 5).rounded(.down) * 5)
    }

    static func attributes(_ flags: TEBFileFlags) -> FileAttributes {
        var a: FileAttributes = []
        if flags.contains(.pad) { a.insert(.padFile) }
        if flags.contains(.hidden) { a.insert(.hidden) }
        if flags.contains(.executable) { a.insert(.executable) }
        if flags.contains(.symlink) { a.insert(.symlink) }
        return a
    }

    static func metadata(_ m: TEBTorrentMetadata) -> TorrentMetadata {
        TorrentMetadata(
            name: m.name,
            infoHashes: InfoHashes(v1: m.infoHashV1, v2: m.infoHashV2),
            files: m.files.map {
                TorrentFileInfo(index: $0.index, path: $0.path, rawPath: $0.rawPath, size: $0.size,
                                attributes: attributes($0.flags), symlinkTarget: $0.symlinkTarget)
            },
            totalSize: m.totalSize,
            pieceLength: Int(m.pieceLength),
            numPieces: Int(m.numPieces),
            comment: m.comment,
            creator: m.creator,
            creationDate: m.creationDate > 0 ? Date(timeIntervalSince1970: TimeInterval(m.creationDate)) : nil,
            isPrivate: m.isPrivate,
            trackers: m.trackers.map { TrackerEntry(url: $0.url, tier: Int($0.tier)) },
            webSeeds: m.webSeeds,
            torrentData: m.torrentData)
    }

    static func fileStatus(_ f: TEBFileStatus) -> FileStatus {
        FileStatus(index: f.index, path: f.path, size: f.size, downloaded: f.downloaded,
                   priority: FilePriority(engineValue: Int(f.priority)),
                   availability: f.availability >= 0 ? f.availability : nil,
                   attributes: attributes(f.flags), firstPiece: Int(f.firstPiece), lastPiece: Int(f.lastPiece))
    }

    static func peer(_ p: TEBPeer) -> PeerSnapshot {
        var sources = Set<PeerSnapshot.Source>()
        if p.sources.contains(.tracker) { sources.insert(.tracker) }
        if p.sources.contains(.DHT) { sources.insert(.dht) }
        if p.sources.contains(.PEX) { sources.insert(.pex) }
        if p.sources.contains(.LSD) { sources.insert(.lsd) }
        if p.sources.contains(.resumeData) { sources.insert(.resumeData) }
        if p.sources.contains(.incoming) { sources.insert(.incoming) }

        // Compact flags in the conventional style, with plain-language descriptions.
        var flags: [String] = []
        var descriptions: [String] = []
        func add(_ flag: String, _ text: String) { flags.append(flag); descriptions.append(text) }
        // libtorrent: `choked` = we choke the peer; `remoteChoked` = the peer chokes us.
        if p.interesting && !p.remoteChoked { add("D", String(localized: "Downloading from this peer")) }
        else if p.interesting { add("d", String(localized: "Interested, but the peer is choking us")) }
        if p.remoteInterested && !p.choked { add("U", String(localized: "Uploading to this peer")) }
        else if p.remoteInterested { add("u", String(localized: "Peer is interested; we’re choking it")) }
        if p.optimisticUnchoke { add("O", String(localized: "Optimistic unchoke")) }
        if p.snubbed { add("S", String(localized: "Snubbed (no data for a while)")) }
        if p.isIncoming { add("I", String(localized: "Incoming connection")) }
        if p.isEncrypted { add("E", String(localized: "Encrypted connection")) }
        if p.isUTP { add("P", String(localized: "µTP transport")) }
        if p.sources.contains(.PEX) { add("X", String(localized: "Found through peer exchange")) }
        if p.sources.contains(.DHT) { add("H", String(localized: "Found through DHT")) }
        if p.sources.contains(.LSD) { add("L", String(localized: "Found on the local network")) }
        if p.onParole { add("?", String(localized: "On parole after a failed hash check")) }

        let host = p.address.contains(":") ? "[\(p.address)]" : p.address
        return PeerSnapshot(
            endpoint: "\(host):\(p.port)",
            client: p.isWebSeed ? String(localized: "Web seed") : (p.client.isEmpty ? String(localized: "Unknown client") : p.client),
            transport: p.isUTP ? .utp : .tcp,
            isEncrypted: p.isEncrypted, isIncoming: p.isIncoming, isSeed: p.isSeed, progress: p.progress,
            downloadRate: p.downloadRate, uploadRate: p.uploadRate, totalDownloaded: p.totalDownload,
            totalUploaded: p.totalUpload, sources: sources, flags: flags.joined(separator: " "),
            flagDescriptions: descriptions, countryCode: nil)
    }

    static func tracker(_ t: TEBTracker, now: Date = Date()) -> TrackerStatus {
        let state: TrackerStatus.State
        if !t.enabled { state = .disabled }
        else if t.updating { state = .updating }
        else if t.fails > 0 || t.lastError != nil { state = .error }
        else if t.announced { state = .working }
        else { state = .notContacted }
        let source: String
        switch t.source {
        case 1: source = String(localized: "Torrent")
        case 2: source = String(localized: "Added")
        case 4: source = String(localized: "Magnet link")
        case 8: source = String(localized: "Tracker exchange")
        default: source = String(localized: "Torrent")
        }
        return TrackerStatus(
            url: t.url, tier: Int(t.tier), state: state, message: t.lastError ?? t.message,
            lastAnnounce: nil,
            nextAnnounce: t.secondsUntilNextAnnounce >= 0 ? now.addingTimeInterval(t.secondsUntilNextAnnounce) : nil,
            lastScrape: nil,
            seeders: t.scrapeComplete >= 0 ? Int(t.scrapeComplete) : nil,
            leechers: t.scrapeIncomplete >= 0 ? Int(t.scrapeIncomplete) : nil,
            downloads: t.scrapeDownloaded >= 0 ? Int(t.scrapeDownloaded) : nil,
            source: source)
    }
}
