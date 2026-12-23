import Foundation
import TorrentiaDomain

/// Builds Transmission "torrent-get" objects from Torrentia's torrent state.
enum TransmissionFields {
    /// Transmission status codes.
    enum Status: Int { case stopped = 0, checkWait = 1, checking = 2, downloadWait = 3, downloading = 4, seedWait = 5, seeding = 6 }

    static func status(_ s: TorrentSnapshot) -> Status {
        switch s.activity {
        case .paused, .error: return .stopped
        case .checkingResumeData: return .checkWait
        case .checkingFiles: return .checking
        case .queued: return s.progress >= 1 ? .seedWait : .downloadWait
        case .downloading, .downloadingMetadata: return s.isPaused ? .stopped : .downloading
        case .seeding, .finished: return s.isPaused ? .stopped : .seeding
        case .movingStorage: return s.progress >= 1 ? .seeding : .downloading
        }
    }

    static func needs(for fields: [String]) -> RemoteTorrentState.Needs {
        var n: RemoteTorrentState.Needs = []
        let f = Set(fields)
        if !f.isDisjoint(with: ["files", "fileStats", "priorities", "wanted", "file-count", "primary-mime-type", "desiredAvailable"]) { n.insert(.files) }
        if !f.isDisjoint(with: ["trackers", "trackerStats", "trackerList"]) { n.insert(.trackers) }
        if !f.isDisjoint(with: ["peers", "peersFrom", "peersGettingFromUs", "peersSendingToUs", "webseedsSendingToUs"]) { n.insert(.peers) }
        if f.contains("webseeds") { n.insert(.webSeeds) }
        if !f.isDisjoint(with: ["comment", "creator", "dateCreated", "magnetLink"]) { n.insert(.metadata) }
        if f.contains("pieces") { n.insert(.pieces) }
        return n
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func dictionary(for state: RemoteTorrentState, id: Int, fields: [String], now: Date) -> [String: Any] {
        let s = state.snapshot
        let speed = TransmissionRPC.speedBytes
        func date(_ d: Date?) -> Int { d.map { Int($0.timeIntervalSince1970) } ?? 0 }
        let files = state.files ?? []
        var d: [String: Any] = [:]
        for field in fields {
            switch field {
            case "id": d[field] = id
            case "hashString": d[field] = (s.infoHashes.v1 ?? s.infoHashes.v2 ?? s.id.rawValue).lowercased()
            case "name": d[field] = s.name
            case "status": d[field] = status(s).rawValue
            case "error": d[field] = s.errorMessage == nil ? 0 : 3
            case "errorString": d[field] = s.errorMessage ?? ""
            case "percentDone": d[field] = s.wantedBytes > 0 ? Double(s.wantedDoneBytes) / Double(s.wantedBytes) : (s.hasMetadata ? 1.0 : 0.0)
            case "percentComplete": d[field] = s.totalBytes > 0 ? Double(s.doneBytes) / Double(s.totalBytes) : 0.0
            case "metadataPercentComplete": d[field] = s.hasMetadata ? 1.0 : 0.0
            case "recheckProgress": d[field] = s.activity.isChecking ? s.progress : 0.0
            case "rateDownload": d[field] = s.downloadRate
            case "rateUpload": d[field] = s.uploadRate
            case "eta": d[field] = s.eta.map { $0.isFinite ? Int($0) : -2 } ?? -1
            case "etaIdle": d[field] = -1
            case "sizeWhenDone": d[field] = s.wantedBytes
            case "leftUntilDone": d[field] = s.remainingBytes
            case "totalSize": d[field] = s.totalBytes
            case "haveValid": d[field] = s.doneBytes
            case "haveUnchecked": d[field] = 0
            case "desiredAvailable": d[field] = files.filter { $0.priority != .skip }.reduce(Int64(0)) { $0 + max(0, $1.size - $1.downloaded) }
            case "downloadedEver": d[field] = s.allTimeDownloaded
            case "uploadedEver": d[field] = s.allTimeUploaded
            case "corruptEver": d[field] = s.failedBytes
            case "uploadRatio": d[field] = s.ratio.isFinite ? s.ratio : -2
            case "addedDate": d[field] = date(s.addedDate)
            case "doneDate": d[field] = date(s.completedDate)
            case "activityDate": d[field] = date([s.lastDownloadDate, s.lastUploadDate].compactMap { $0 }.max())
            case "startDate": d[field] = date(s.addedDate)
            case "editDate": d[field] = 0
            case "dateCreated": d[field] = date(state.creationDate)
            case "secondsDownloading": d[field] = Int(max(0, s.activeDuration - s.seedingDuration))
            case "secondsSeeding": d[field] = Int(s.seedingDuration)
            case "isFinished": d[field] = s.progress >= 1 && s.isPaused
            case "isPrivate": d[field] = s.isPrivate
            case "isStalled": d[field] = (s.activity.isDownloadingLike && s.downloadRate == 0) || (s.activity == .seeding && s.uploadRate == 0 && s.connectedPeers == 0)
            case "downloadDir": d[field] = s.savePath
            case "comment": d[field] = state.comment ?? ""
            case "creator": d[field] = state.creator ?? ""
            case "magnetLink": d[field] = state.magnetLink ?? ""
            case "pieceCount": d[field] = s.numPieces
            case "pieceSize": d[field] = s.pieceLength
            case "pieces": d[field] = state.pieceBitfield?.base64EncodedString() ?? ""
            case "queuePosition": d[field] = max(0, s.queuePosition)
            case "peersConnected": d[field] = s.connectedPeers
            case "peersGettingFromUs": d[field] = (state.peers ?? []).filter { $0.uploadRate > 0 }.count
            case "peersSendingToUs": d[field] = (state.peers ?? []).filter { $0.downloadRate > 0 }.count
            case "webseedsSendingToUs": d[field] = 0
            case "peer-limit", "maxConnectedPeers": d[field] = s.maxConnections
            case "downloadLimit": d[field] = state.downloadLimit / speed
            case "downloadLimited": d[field] = state.downloadLimit > 0
            case "uploadLimit": d[field] = state.uploadLimit / speed
            case "uploadLimited": d[field] = state.uploadLimit > 0
            case "honorsSessionLimits": d[field] = !state.ignoresGlobalLimits
            case "bandwidthPriority": d[field] = state.priority == .high ? 1 : (state.priority == .low ? -1 : 0)
            case "seedRatioMode": d[field] = state.seedingLimits == nil ? 0 : (state.seedingLimits?.ratio == nil ? 2 : 1)
            case "seedRatioLimit": d[field] = state.seedingLimits?.ratio ?? 2.0
            case "seedIdleMode": d[field] = state.seedingLimits == nil ? 0 : (state.seedingLimits?.idleMinutes == nil ? 2 : 1)
            case "seedIdleLimit": d[field] = state.seedingLimits?.idleMinutes ?? 30
            case "labels": d[field] = state.labels
            case "group": d[field] = state.groupName ?? ""
            case "sequential_download", "sequentialDownload": d[field] = s.isSequential
            case "file-count": d[field] = files.count
            case "files": d[field] = files.map { ["name": $0.path, "length": $0.size, "bytesCompleted": $0.downloaded,
                                                  "begin_piece": $0.firstPiece, "end_piece": $0.lastPiece + 1] as [String: Any] }
            case "fileStats": d[field] = files.map { ["bytesCompleted": $0.downloaded, "wanted": $0.priority != .skip, "priority": priority($0.priority)] as [String: Any] }
            case "priorities": d[field] = files.map { priority($0.priority) }
            case "wanted": d[field] = files.map { $0.priority != .skip ? 1 : 0 }
            case "primary-mime-type": d[field] = primaryMimeType(files)
            case "trackers":
                d[field] = (state.trackers ?? []).enumerated().map { i, t in
                    ["announce": t.url, "id": i, "scrape": "", "sitename": t.host, "tier": t.tier] as [String: Any]
                }
            case "trackerList": d[field] = trackerList(state.trackers ?? [])
            case "trackerStats":
                d[field] = (state.trackers ?? []).enumerated().map { i, t in trackerStat(t, id: i) }
            case "webseeds": d[field] = state.webSeeds ?? []
            case "peers": d[field] = (state.peers ?? []).map(peer)
            case "peersFrom": d[field] = peersFrom(state.peers ?? [])
            case "torrentFile": d[field] = ""
            case "manualAnnounceTime": d[field] = -1
            default: break
            }
        }
        return d
    }

    static func priority(_ p: FilePriority) -> Int {
        switch p {
        case .high: 1
        case .low: -1
        default: 0
        }
    }

    static func trackerList(_ trackers: [TrackerStatus]) -> String {
        var lines: [String] = []
        var lastTier: Int?
        for t in trackers.sorted(by: { $0.tier < $1.tier }) {
            if let lastTier, lastTier != t.tier { lines.append("") }
            lines.append(t.url)
            lastTier = t.tier
        }
        return lines.joined(separator: "\n")
    }

    /// One tracker per line; a blank line starts the next tier.
    static func parseTrackerList(_ text: String) -> [TrackerEntry] {
        var tier = 0, entries: [TrackerEntry] = [], sawURLInTier = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if sawURLInTier { tier += 1; sawURLInTier = false }
                continue
            }
            if !entries.contains(where: { $0.url == line }) { entries.append(TrackerEntry(url: line, tier: tier)); sawURLInTier = true }
        }
        return entries
    }

    static func trackerStat(_ t: TrackerStatus, id: Int) -> [String: Any] {
        let working = t.state == .working
        return [
            "announce": t.url, "host": t.host, "sitename": t.host, "id": id, "tier": t.tier, "isBackup": false,
            "announceState": t.state == .updating ? 2 : 1, "scrapeState": 1,
            "hasAnnounced": t.lastAnnounce != nil, "lastAnnounceSucceeded": working,
            "lastAnnounceResult": t.message ?? (working ? "Success" : ""), "lastAnnounceTime": t.lastAnnounce.map { Int($0.timeIntervalSince1970) } ?? 0,
            "lastAnnounceTimedOut": false, "lastAnnouncePeerCount": 0, "lastAnnounceStartTime": 0,
            "nextAnnounceTime": t.nextAnnounce.map { Int($0.timeIntervalSince1970) } ?? 0,
            "hasScraped": t.lastScrape != nil, "lastScrapeSucceeded": t.lastScrape != nil, "lastScrapeResult": "",
            "lastScrapeTime": t.lastScrape.map { Int($0.timeIntervalSince1970) } ?? 0, "lastScrapeTimedOut": false,
            "lastScrapeStartTime": 0, "nextScrapeTime": 0,
            "seederCount": t.seeders ?? -1, "leecherCount": t.leechers ?? -1, "downloadCount": t.downloads ?? -1,
            "scrape": "",
        ]
    }

    static func peer(_ p: PeerSnapshot) -> [String: Any] {
        let (address, port) = splitEndpoint(p.endpoint)
        return [
            "address": address, "port": port, "clientName": p.client, "isEncrypted": p.isEncrypted, "isIncoming": p.isIncoming,
            "isUTP": p.transport == .utp, "progress": p.progress, "rateToClient": p.downloadRate, "rateToPeer": p.uploadRate,
            "isDownloadingFrom": p.downloadRate > 0, "isUploadingTo": p.uploadRate > 0, "flagStr": p.flags.replacingOccurrences(of: " ", with: ""),
            "clientIsChoked": false, "clientIsInterested": p.downloadRate > 0, "peerIsChoked": false, "peerIsInterested": p.uploadRate > 0,
            "bytes_to_client": p.totalDownloaded, "bytes_to_peer": p.totalUploaded,
        ]
    }

    static func peersFrom(_ peers: [PeerSnapshot]) -> [String: Int] {
        var counts = ["fromCache": 0, "fromDht": 0, "fromIncoming": 0, "fromLpd": 0, "fromLtep": 0, "fromPex": 0, "fromTracker": 0]
        for p in peers {
            if p.isIncoming { counts["fromIncoming", default: 0] += 1; continue }
            if p.sources.contains(.tracker) { counts["fromTracker", default: 0] += 1 }
            else if p.sources.contains(.dht) { counts["fromDht", default: 0] += 1 }
            else if p.sources.contains(.pex) { counts["fromPex", default: 0] += 1 }
            else if p.sources.contains(.lsd) { counts["fromLpd", default: 0] += 1 }
            else if p.sources.contains(.resumeData) { counts["fromCache", default: 0] += 1 }
        }
        return counts
    }

    /// "1.2.3.4:6881" or "[::1]:6881" → address and port.
    static func splitEndpoint(_ endpoint: String) -> (String, Int) {
        if endpoint.hasPrefix("["), let close = endpoint.firstIndex(of: "]") {
            let host = String(endpoint[endpoint.index(after: endpoint.startIndex)..<close])
            let port = Int(endpoint[endpoint.index(after: close)...].dropFirst()) ?? 0
            return (host, port)
        }
        guard let colon = endpoint.lastIndex(of: ":") else { return (endpoint, 0) }
        return (String(endpoint[..<colon]), Int(endpoint[endpoint.index(after: colon)...]) ?? 0)
    }

    static func primaryMimeType(_ files: [FileStatus]) -> String {
        var bytes: [String: Int64] = [:]
        for f in files {
            let ext = (PartSuffix.removing(from: f.path) as NSString).pathExtension.lowercased()
            let kind: String
            switch ext {
            case "mkv", "mp4", "m4v", "avi", "mov", "webm", "wmv", "ts": kind = "video/" + ext
            case "mp3", "flac", "m4a", "aac", "wav", "ogg", "opus": kind = "audio/" + ext
            case "jpg", "jpeg", "png", "gif", "webp": kind = "image/" + ext
            case "iso", "img", "dmg": kind = "application/octet-stream"
            case "zip", "rar", "7z": kind = "application/" + ext
            case "pdf", "epub": kind = "application/" + ext
            case "txt", "nfo", "srt": kind = "text/plain"
            default: kind = "application/octet-stream"
            }
            bytes[kind, default: 0] += f.size
        }
        return bytes.max { $0.value < $1.value }?.key ?? "application/octet-stream"
    }
}

/// Key names: Transmission 4.1's JSON-RPC 2.0 form uses snake_case for everything the classic
/// form spells in kebab-case or camelCase.
enum TransmissionKeys {
    static func snake(_ key: String) -> String {
        var out = ""
        let chars = Array(key)
        for (i, c) in chars.enumerated() {
            if c == "-" { out.append("_"); continue }
            if c.isUppercase {
                let prev = i > 0 ? chars[i - 1] : nil
                let next = i + 1 < chars.count ? chars[i + 1] : nil
                let startsWord = (prev.map { $0.isLowercase || $0.isNumber } ?? false) || (prev?.isUppercase == true && next?.isLowercase == true)
                if startsWord && !out.hasSuffix("_") { out.append("_") }
                out.append(Character(c.lowercased()))
            } else {
                out.append(c)
            }
        }
        return out
    }

    static func toSnake(_ value: Any) -> Any {
        if let d = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in d { out[snake(k)] = toSnake(v) }
            return out
        }
        if let a = value as? [Any] { return a.map(toSnake) }
        return value
    }

    static func toSnake(_ d: [String: Any]) -> [String: Any] { toSnake(d as Any) as? [String: Any] ?? [:] }

    /// Every classic key Torrentia reads, so snake_case requests can be mapped back.
    static let known: [String] = [
        "ids", "fields", "format", "delete-local-data", "location", "move", "path", "name", "filename", "metainfo", "download-dir",
        "paused", "labels", "files-wanted", "files-unwanted", "priority-high", "priority-low", "priority-normal", "peer-limit",
        "bandwidthPriority", "downloadLimit", "downloadLimited", "uploadLimit", "uploadLimited", "honorsSessionLimits",
        "seedRatioLimit", "seedRatioMode", "seedIdleLimit", "seedIdleMode", "trackerAdd", "trackerRemove", "trackerReplace",
        "trackerList", "queuePosition", "group", "sequential_download", "ip_protocol",
        "incomplete-dir", "incomplete-dir-enabled", "rename-partial-files", "start-added-torrents", "trash-original-torrent-files",
        "speed-limit-down", "speed-limit-down-enabled", "speed-limit-up", "speed-limit-up-enabled", "alt-speed-down", "alt-speed-up",
        "alt-speed-enabled", "alt-speed-time-enabled", "download-queue-size", "seed-queue-size", "seedRatioLimited",
        "idle-seeding-limit", "idle-seeding-limit-enabled", "peer-limit-global", "peer-limit-per-torrent", "peer-port",
        "peer-port-random-on-start", "port-forwarding-enabled", "dht-enabled", "pex-enabled", "lpd-enabled", "utp-enabled",
        "encryption", "blocklist-enabled", "blocklist-url", "queue-stalled-enabled", "queue-stalled-minutes",
        // torrent-get fields
        "id", "hashString", "status", "error", "errorString", "percentDone", "percentComplete", "metadataPercentComplete",
        "recheckProgress", "rateDownload", "rateUpload", "eta", "etaIdle", "sizeWhenDone", "leftUntilDone", "totalSize",
        "haveValid", "haveUnchecked", "desiredAvailable", "downloadedEver", "uploadedEver", "corruptEver", "uploadRatio",
        "addedDate", "doneDate", "activityDate", "startDate", "editDate", "dateCreated", "secondsDownloading", "secondsSeeding",
        "isFinished", "isPrivate", "isStalled", "downloadDir", "comment", "creator", "magnetLink", "pieceCount", "pieceSize",
        "pieces", "peersConnected", "peersGettingFromUs", "peersSendingToUs", "webseedsSendingToUs", "maxConnectedPeers",
        "file-count", "files", "fileStats", "priorities", "wanted", "primary-mime-type", "trackers", "trackerStats", "webseeds",
        "peers", "peersFrom", "torrentFile", "manualAnnounceTime",
    ]
    static let fromSnake: [String: String] = Dictionary(known.map { (snake($0), $0) }, uniquingKeysWith: { a, _ in a })

    static func legacy(_ key: String) -> String { fromSnake[key] ?? key }

    /// Maps a JSON-RPC 2.0 params object (and its "fields" list) to classic names.
    static func toLegacy(_ params: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (k, v) in params {
            let key = legacy(k)
            if key == "fields", let list = v as? [String] { out[key] = list.map(legacy) } else { out[key] = v }
        }
        return out
    }
}
