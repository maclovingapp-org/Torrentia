import Foundation
import TorrentiaDomain
import TorrentiaEngine
import TorrentiaRemote

/// The Transmission protocol and the full browser remote read and change the library through
/// the same actions as the Mac UI. Folders must already be ones Torrentia may use: the
/// sandbox can't write anywhere else, and a remote client can't grant access.
extension RemoteDataSource: RemoteControlExtendedDataSource {
    var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    func remoteStates(_ ids: [TorrentID]?, needs: RemoteTorrentState.Needs) async -> [RemoteTorrentState] {
        let base: [RemoteTorrentState] = await MainActor.run {
            let rows = ids.map { $0.compactMap { app.store.rows[$0] } } ?? Array(app.store.rows.values)
            let labelNames = Dictionary(app.settings.labels.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            let groupNames = Dictionary(app.settings.groups.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            return rows.map { row in
                var state = RemoteTorrentState(snapshot: row.snapshot)
                let meta = app.userMetadata[row.id]
                state.labels = row.labelIDs.compactMap { labelNames[$0] }
                state.priority = meta?.bandwidthPriority ?? .normal
                state.ignoresGlobalLimits = meta?.ignoresGlobalLimits ?? false
                let own = app.automation.userLimits(row)
                state.downloadLimit = own.down
                state.uploadLimit = own.up
                state.seedingLimits = meta?.seedingLimits
                state.groupName = row.groupID.flatMap { groupNames[$0] }
                return state
            }
        }
        guard !needs.isEmpty else { return base }
        let engine = await MainActor.run { app.engine }
        var result: [RemoteTorrentState] = []
        for var state in base {
            let id = state.snapshot.id
            if needs.contains(.files) { state.files = await engine.files(id) ?? [] }
            if needs.contains(.trackers) || needs.contains(.metadata) { state.trackers = await engine.trackers(id) ?? [] }
            if needs.contains(.peers) { state.peers = await engine.peers(id) ?? [] }
            if needs.contains(.webSeeds) { state.webSeeds = await engine.webSeeds(id) }
            if needs.contains(.metadata) {
                if let meta = await engine.metadata(id) {
                    state.comment = meta.comment; state.creator = meta.creator; state.creationDate = meta.creationDate
                }
                state.magnetLink = MagnetLink.make(infoHashes: state.snapshot.infoHashes, name: state.snapshot.name,
                                                   trackers: (state.trackers ?? []).map(\.url))
            }
            if needs.contains(.pieces), let map = await engine.pieceMap(id) {
                state.pieceBitfield = Self.bitfield(map.states.map { $0 == PieceMap.State.have.rawValue })
            }
            result.append(state)
        }
        return result
    }

    static func bitfield(_ have: [Bool]) -> Data {
        var bytes = [UInt8](repeating: 0, count: (have.count + 7) / 8)
        for (i, h) in have.enumerated() where h { bytes[i / 8] |= 0x80 >> UInt8(i % 8) }
        return Data(bytes)
    }

    func remoteChange(_ ids: [TorrentID], _ c: RemoteTorrentChanges) async throws {
        try await MainActor.run {
            if c.downloadLimit != nil || c.uploadLimit != nil {
                for id in ids {
                    guard let row = app.store.rows[id] else { continue }
                    let own = app.automation.userLimits(row)
                    app.setLimits(download: c.downloadLimit ?? own.down, upload: c.uploadLimit ?? own.up, [id])
                }
            }
            if let p = c.priority { app.setBandwidthPriority(p, ids) }
            if let on = c.ignoresGlobalLimits { app.setIgnoresGlobalLimits(on, ids) }
            if let limits = c.seedingLimits {
                app.updateMetadata(ids) { $0.seedingLimits = limits }
                ids.forEach { app.policyStopped.remove($0) }
            }
            if let names = c.labels { setLabels(names, ids) }
            if let seq = c.sequential { app.setSequential(seq, ids) }
            if let group = c.groupName {
                let id = group.flatMap { name in app.settings.groups.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id }
                if group != nil && id == nil { throw RemoteActionError("There’s no bandwidth group called “\(group ?? "")”.") }
                app.setGroup(id, ids)
            }
        }
        let engine = await MainActor.run { app.engine }
        if let peers = c.peerLimit {
            for id in ids {
                let uploads = await MainActor.run { app.store.rows[id]?.snapshot.maxUploads ?? 0 }
                await engine.setPeerLimits([id], connections: peers, uploads: uploads)
            }
        }
        if let priorities = c.filePriorities, let id = ids.first {
            for priority in FilePriority.allCases {
                let indexes = IndexSet(priorities.filter { $0.value == priority }.map(\.key))
                if !indexes.isEmpty { await engine.setFilePriority(id, indexes: indexes, priority: priority) }
            }
        }
        if let trackers = c.trackers, let id = ids.first {
            let invalid = trackers.filter { !["http", "https", "udp", "wss"].contains(URL(string: $0.url)?.scheme?.lowercased() ?? "") }
            guard invalid.isEmpty else { throw RemoteActionError("“\(invalid[0].url.prefix(80))” isn’t a tracker address.") }
            await engine.replaceTrackers(id, trackers)
        }
        await engine.refresh()
    }

    @MainActor private func setLabels(_ names: [String], _ ids: [TorrentID]) {
        var labelIDs: [UUID] = []
        for raw in names.prefix(20) {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 60 else { continue }
            if let existing = app.settings.labels.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                labelIDs.append(existing.id)
            } else {
                let label = TorrentLabel(name: name)
                app.settings.labels.append(label)
                labelIDs.append(label.id)
            }
        }
        app.updateMetadata(ids) { $0.labelIDs = labelIDs }
    }

    func remoteAction(_ ids: [TorrentID], _ action: RemoteTorrentAction) async throws {
        switch action {
        case .startNow: await MainActor.run { app.forceStart(ids) }
        case .verify: await MainActor.run { app.verify(ids) }
        case .reannounce: await MainActor.run { app.reannounce(ids) }
        case .queue(let move): await MainActor.run { app.moveInQueue(move, ids) }
        case .move(let path, let moveData):
            let folder = URL(fileURLWithPath: path).standardizedFileURL
            guard await app.bookmarks.accessCovering(path: folder.path) != nil else {
                throw RemoteActionError("Torrentia can’t use “\(folder.lastPathComponent)”. Choose that folder on the Mac first (Move Data… or Settings › Downloads).")
            }
            await MainActor.run { moveData ? app.moveData(ids, to: folder) : app.locateData(ids, in: folder) }
        case .rename(let from, let to):
            guard let id = ids.first else { return }
            let name = to.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { throw RemoteActionError("That isn’t a usable name.") }
            let engine = await MainActor.run { app.engine }
            guard let files = await engine.files(id) else { throw RemoteActionError("This torrent has no files yet.") }
            let top = files.first.map { $0.path.split(separator: "/").first.map(String.init) ?? $0.path } ?? ""
            if PartSuffix.removing(from: from) == PartSuffix.removing(from: top) {
                await MainActor.run { app.renameTorrent(id, to: name) }
                return
            }
            // A single file inside the torrent.
            guard let file = files.first(where: { PartSuffix.removing(from: $0.path) == PartSuffix.removing(from: from) }) else {
                throw RemoteActionError("There’s no file at “\(from.prefix(120))” in this torrent.")
            }
            let parent = (file.path as NSString).deletingLastPathComponent
            let newName = PartSuffix.has(file.path) ? PartSuffix.adding(to: name) : name
            await engine.renameFile(id, index: file.index, to: parent.isEmpty ? newName : parent + "/" + newName)
        }
    }

    func remoteAdd(_ request: RemoteAddRequest) async throws -> RemoteAddResult {
        try await app.add.addFromRemote(request)
    }

    func remoteSettings() async -> RemoteSessionSettings {
        await MainActor.run {
            let s = app.settings, e = s.engine
            var r = RemoteSessionSettings()
            r.downloadFolder = app.downloadFolderPath
            r.incompleteFolder = app.incompleteFolderPath
            r.incompleteFolderEnabled = s.incompleteFolderEnabled
            r.partSuffix = s.partSuffixEnabled
            r.startAddedTorrents = !s.startTorrentsPaused
            r.trashTorrentFiles = s.trashTorrentFileAfterAdding
            r.downloadLimit = e.downloadLimit; r.uploadLimit = e.uploadLimit
            r.alternativeDownloadLimit = e.alternativeDownloadLimit; r.alternativeUploadLimit = e.alternativeUploadLimit
            r.alternativeSpeedsEnabled = e.alternativeSpeedsEnabled
            r.scheduleEnabled = s.schedule.isEnabled
            r.maxActiveDownloads = e.maxActiveDownloads; r.maxActiveSeeds = e.maxActiveSeeds
            r.seedRatioLimit = .some(s.seedingLimits.ratio)
            r.idleSeedingMinutes = .some(s.seedingLimits.idleMinutes)
            r.maxConnections = e.maxConnections; r.maxConnectionsPerTorrent = e.maxConnectionsPerTorrent
            r.listenPort = app.listenStatus.listenPort > 0 ? app.listenStatus.listenPort : s.chosenListenPort
            r.randomPortOnLaunch = e.randomizePortOnLaunch
            r.portForwarding = e.enableUPnP || e.enableNATPMP
            r.dht = e.enableDHT; r.pex = e.enablePEX; r.lsd = e.enableLSD; r.utp = e.enableUTP
            r.encryption = e.encryption
            r.blocklistEnabled = s.blocklist.isEnabled; r.blocklistURL = s.blocklist.urlString
            r.blocklistRuleCount = s.blocklist.ruleCount
            r.stalledEnabled = true
            r.stalledMinutes = Int(s.stallPolicy.threshold / 60)
            return r
        }
    }

    func remoteApplySettings(_ r: RemoteSessionSettings) async throws {
        if let path = r.downloadFolder, path != (await MainActor.run { app.downloadFolderPath }) {
            guard let url = await app.bookmarks.accessCovering(path: path).map({ _ in URL(fileURLWithPath: path) }) else {
                throw RemoteActionError("Torrentia can’t use that download folder. Choose it on the Mac first.")
            }
            await app.setDefaultDownloadFolder(url)
        }
        if let path = r.incompleteFolder, !path.isEmpty, path != (await MainActor.run { app.incompleteFolderPath }) {
            guard await app.bookmarks.accessCovering(path: path) != nil,
                  let record = try? await app.bookmarks.remember(URL(fileURLWithPath: path), role: .downloadFolder, key: "incomplete-folder") else {
                throw RemoteActionError("Torrentia can’t use that unfinished-downloads folder. Choose it on the Mac first.")
            }
            await MainActor.run { app.settings.incompleteFolderBookmark = record.id }
        }
        try await MainActor.run {
            var s = app.settings
            if let v = r.incompleteFolderEnabled { s.incompleteFolderEnabled = v }
            if let v = r.partSuffix { s.partSuffixEnabled = v }
            if let v = r.startAddedTorrents { s.startTorrentsPaused = !v }
            if let v = r.trashTorrentFiles { s.trashTorrentFileAfterAdding = v }
            if let v = r.downloadLimit { s.engine.downloadLimit = max(0, v) }
            if let v = r.uploadLimit { s.engine.uploadLimit = max(0, v) }
            if let v = r.alternativeDownloadLimit { s.engine.alternativeDownloadLimit = max(0, v) }
            if let v = r.alternativeUploadLimit { s.engine.alternativeUploadLimit = max(0, v) }
            if let v = r.alternativeSpeedsEnabled { s.engine.alternativeSpeedsEnabled = v }
            if let v = r.scheduleEnabled { s.schedule.isEnabled = v }
            if let v = r.maxActiveDownloads { s.engine.maxActiveDownloads = min(max(1, v), 500) }
            if let v = r.maxActiveSeeds { s.engine.maxActiveSeeds = min(max(0, v), 500) }
            if let v = r.seedRatioLimit { s.seedingLimits.ratio = v.map { max(0, $0) } }
            if let v = r.idleSeedingMinutes { s.seedingLimits.idleMinutes = v.map { max(1, $0) } }
            if let v = r.maxConnections { s.engine.maxConnections = min(max(20, v), 5000) }
            if let v = r.maxConnectionsPerTorrent { s.engine.maxConnectionsPerTorrent = min(max(5, v), 1000) }
            if let v = r.listenPort {
                guard (1024...65535).contains(v) else { throw RemoteActionError("The port must be between 1024 and 65535.") }
                s.chosenListenPort = v
            }
            if let v = r.randomPortOnLaunch { s.engine.randomizePortOnLaunch = v }
            if let v = r.portForwarding { s.engine.enableUPnP = v; s.engine.enableNATPMP = v }
            if let v = r.dht { s.engine.enableDHT = v }
            if let v = r.pex { s.engine.enablePEX = v }
            if let v = r.lsd { s.engine.enableLSD = v }
            if let v = r.utp {
                guard v || s.engine.enableTCP else { throw RemoteActionError("TCP or µTP must stay on.") }
                s.engine.enableUTP = v
            }
            if let v = r.encryption { s.engine.encryption = v }
            if let v = r.blocklistURL {
                guard v.isEmpty || v.lowercased().hasPrefix("https://") else { throw RemoteActionError("Blocklist addresses must use HTTPS.") }
                s.blocklist.urlString = v
            }
            if let v = r.blocklistEnabled { s.blocklist.isEnabled = v }
            if let v = r.stalledMinutes { s.stallPolicy.threshold = TimeInterval(min(max(1, v), 1440) * 60) }
            let problems = s.engine.validationProblems()
            guard problems.isEmpty else { throw RemoteActionError(problems[0]) }
            app.settings = s
        }
    }

    func remoteStatistics() async -> RemoteStatistics {
        await MainActor.run {
            let a = app.statistics.allTime
            return RemoteStatistics(downloaded: a.downloaded, uploaded: a.uploaded, secondsActive: a.secondsActive,
                                    sessions: a.sessions, torrentsAdded: a.torrentsAdded)
        }
    }

    func remoteGroups() async -> [RemoteBandwidthGroup] {
        await MainActor.run { app.settings.groups.map { RemoteBandwidthGroup(name: $0.name, downloadLimit: $0.downloadLimit, uploadLimit: $0.uploadLimit) } }
    }

    func remoteSetGroup(_ group: RemoteBandwidthGroup) async throws {
        let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60 else { throw RemoteActionError("Group names must be 1 to 60 characters.") }
        await MainActor.run {
            if let i = app.settings.groups.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                app.settings.groups[i].downloadLimit = max(0, group.downloadLimit)
                app.settings.groups[i].uploadLimit = max(0, group.uploadLimit)
            } else {
                app.settings.groups.append(BandwidthGroup(name: name, downloadLimit: max(0, group.downloadLimit), uploadLimit: max(0, group.uploadLimit)))
            }
        }
    }

    func remotePortTest(ipv6: Bool) async -> Bool? {
        let port = await MainActor.run { app.listenStatus.listenPort }
        switch await OutsidePortCheck.check(port: port, family: ipv6 ? .ipv6 : .ipv4) {
        case .open: return true
        case .closed: return false
        case .unavailable: return nil
        }
    }

    func remoteUpdateBlocklist() async throws -> Int {
        await app.automation.reloadBlocklist(download: true)
        let b = await MainActor.run { app.settings.blocklist }
        if let error = b.lastError { throw RemoteActionError(error) }
        return b.ruleCount
    }

    func remoteFreeSpace(_ path: String) async -> (free: Int64, total: Int64)? {
        await Task.detached {
            let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
            guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys),
                  let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
            return (free, Int64(values.volumeTotalCapacity ?? 0))
        }.value
    }
}
