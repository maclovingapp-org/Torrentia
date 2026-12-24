import AppKit
import Foundation
import TorrentiaDomain
import TorrentiaEngine

enum InspectorTab: String, CaseIterable, Identifiable, Codable {
    case overview, activity, files, peers, trackers, pieces, options
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: String(localized: "Overview")
        case .activity: String(localized: "Activity")
        case .files: String(localized: "Files")
        case .peers: String(localized: "Peers")
        case .trackers: String(localized: "Trackers")
        case .pieces: String(localized: "Pieces")
        case .options: String(localized: "Options")
        }
    }
    var symbolName: String {
        switch self {
        case .overview: "info.circle"
        case .activity: "chart.xyaxis.line"
        case .files: "doc.on.doc"
        case .peers: "person.2"
        case .trackers: "antenna.radiowaves.left.and.right"
        case .pieces: "square.grid.3x3.square"
        case .options: "slider.horizontal.3"
        }
    }
}

enum PresentedSheet: Identifiable, Equatable {
    case addTorrent(AddTorrentDraft.ID)
    case addMagnet
    case chooseFolder
    case moveData([TorrentID])
    case locateData([TorrentID])
    case editTrackers(TorrentID)
    case renameTorrent(TorrentID)

    var id: String {
        switch self {
        case .addTorrent(let id): "add-\(id)"
        case .addMagnet: "magnet"
        case .chooseFolder: "folder"
        case .moveData: "move"
        case .locateData: "locate"
        case .editTrackers(let id): "trackers-\(id.rawValue)"
        case .renameTorrent(let id): "rename-\(id.rawValue)"
        }
    }
}

/// A pending "remove" confirmation. Removing only the torrent and removing its downloaded
/// data are distinct requests with distinct confirmations.
struct RemovalRequest: Identifiable, Equatable {
    var id = UUID()
    var torrentIDs: [TorrentID]
    var deleteData: Bool
    var names: [String]
    var destinations: [String]
    var totalBytes: Int64
}

extension AppModel {
    /// Torrents a command applies to: the selection, or nothing.
    var targetIDs: [TorrentID] { store.selectedIDs }
    var hasSelection: Bool { !store.selection.isEmpty }
    /// A main-window modal is open; menu items that would open another one are disabled meanwhile.
    var isModalOpen: Bool { presentedSheet != nil || removalRequest != nil }

    func start(_ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        ids.forEach { policyOverrides.insert($0); policyStopped.remove($0) }
        Task { await engine.resume(ids); await engine.refresh() }
    }

    func pause(_ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        Task { await engine.pause(ids); await engine.refresh() }
    }

    func forceStart(_ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        ids.forEach { policyOverrides.insert($0) }
        Task { await engine.forceStart(ids); await engine.refresh() }
    }

    func verify(_ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        Task { await engine.recheck(ids); await engine.refresh() }
    }

    func reannounce(_ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        Task { await engine.reannounce(ids) }
    }

    func startAll() {
        let ids = Array(store.rows.keys)
        ids.forEach { policyOverrides.insert($0) }
        Task { await engine.resumeAll(); await engine.refresh() }
    }

    func pauseAll() { Task { await engine.pauseAll(); await engine.refresh() } }

    func toggleAlternativeSpeeds() {
        settings.engine.alternativeSpeedsEnabled.toggle()
    }

    func moveInQueue(_ move: QueueMove, _ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        Task { await engine.move(ids, move); await engine.refresh() }
    }

    func setSequential(_ on: Bool, _ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        Task { await engine.setSequential(ids, on); await engine.refresh() }
    }

    /// Raises the first and last piece of every wanted file to top priority, so media players and
    /// archive tools can read a file's header and index early. libtorrent keeps it until restart.
    func prioritizeFirstAndLastPieces(_ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        Task {
            for id in ids {
                guard let files = await engine.files(id) else { continue }
                let pieces = Set(files.filter { $0.priority != .skip && $0.size > 0 }.flatMap { [$0.firstPiece, $0.lastPiece] })
                if !pieces.isEmpty { await engine.setPiecePriority(id, pieces: Array(pieces).sorted(), priority: 7) }
            }
        }
    }

    /// Sets torrents' own speed limits. They're remembered apart from the engine's limits, so
    /// bandwidth groups and priorities can lower them for a while without losing them.
    func setLimits(download: Int, upload: Int, _ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        updateMetadata(ids) { $0.downloadLimit = download; $0.uploadLimit = upload }
        Task {
            await engine.setLimits(ids, download: download, upload: upload)
            automation.rebalanceGroups()
            await engine.refresh()
        }
    }

    /// Transfer priority: the torrent's share of a global speed limit.
    func setBandwidthPriority(_ priority: BandwidthPriority, _ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        updateMetadata(ids) { $0.bandwidthPriority = priority == .normal ? nil : priority }
        automation.updatePollers()
        automation.rebalanceGroups()
    }

    /// Lets a torrent's own limits apply even when the global limits are lower.
    func setIgnoresGlobalLimits(_ on: Bool, _ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        updateMetadata(ids) { $0.ignoresGlobalLimits = on ? true : nil }
        automation.updatePollers()
        automation.rebalanceGroups()
    }

    func setLabel(_ label: UUID?, _ ids: [TorrentID]? = nil, exclusive: Bool = false) {
        let ids = ids ?? targetIDs
        updateMetadata(ids) { meta in
            guard let label else { meta.labelIDs = []; return }
            if exclusive { meta.labelIDs = [label]; return }
            if meta.labelIDs.contains(label) { meta.labelIDs.removeAll { $0 == label } } else { meta.labelIDs.append(label) }
        }
    }

    func setGroup(_ group: UUID?, _ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        updateMetadata(ids) { $0.groupID = group }
        automation.rebalanceGroups()
    }

    func setFilePriority(_ id: TorrentID, indexes: IndexSet, priority: FilePriority) {
        Task { await engine.setFilePriority(id, indexes: indexes, priority: priority); await engine.refresh() }
    }

    // MARK: Pasteboard and Finder

    func copyMagnetLinks(_ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        Task {
            var links: [String] = []
            for id in ids {
                guard let row = store.rows[id] else { continue }
                let trackers = (await engine.trackers(id) ?? []).map(\.url)
                links.append(MagnetLink.make(infoHashes: row.snapshot.infoHashes, name: row.name, trackers: trackers))
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(links.joined(separator: "\n"), forType: .string)
        }
    }

    func copyNames(_ ids: [TorrentID]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ids.compactMap { store.rows[$0]?.name }.joined(separator: "\n"), forType: .string)
    }

    func copyInfoHashes(_ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        let text = ids.compactMap { store.rows[$0]?.snapshot.infoHashes }.map { h in
            [h.v1, h.v2].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Top-level on-disk item of a torrent (its folder or single file).
    func contentURL(_ id: TorrentID) -> URL? {
        guard let row = store.rows[id], row.snapshot.hasMetadata, !row.snapshot.savePath.isEmpty else { return nil }
        return URL(fileURLWithPath: row.snapshot.savePath).appendingPathComponent(row.name)
    }

    /// Counts a finished download on the Dock badge while Torrentia is in the background.
    func noteFinishedDownload(_ id: TorrentID) {
        dockTile.noteFinished(enabled: settings.badgeFinishedDownloads, appIsActive: NSApp?.isActive ?? true)
    }

    func revealInFinder(_ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        let urls = ids.compactMap { id -> URL? in
            guard let url = contentURL(id) else { return store.rows[id].map { URL(fileURLWithPath: $0.snapshot.savePath) } }
            return FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()
        }
        guard !urls.isEmpty else { return }
        Task {
            for url in urls { await bookmarks.accessCovering(path: url.path) }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }

    // MARK: Removal

    /// Asks for confirmation (unless disabled for the plain removal). Removing data always confirms.
    func requestRemoval(deleteData: Bool, _ ids: [TorrentID]? = nil) {
        let ids = ids ?? targetIDs
        guard !ids.isEmpty else { return }
        let rows = ids.compactMap { store.rows[$0] }
        let request = RemovalRequest(torrentIDs: ids, deleteData: deleteData, names: rows.map(\.name),
                                     destinations: Array(Set(rows.map(\.snapshot.savePath))).sorted(),
                                     totalBytes: rows.reduce(0) { $0 + $1.snapshot.doneBytes })
        if !deleteData && !settings.confirmBeforeRemoving {
            performRemoval(request)
        } else {
            removalRequest = request
        }
    }

    /// Removes torrents; when `deleteData` is set, their files go to the Trash (recoverable)
    /// once libtorrent has closed them.
    func performRemoval(_ request: RemovalRequest) {
        removalRequest = nil
        store.selection.subtract(request.torrentIDs)
        Task {
            if request.deleteData {
                for id in request.torrentIDs { pendingTrash[id] = await trashTargets(id) }
            }
            await engine.remove(request.torrentIDs)
            await library.audit(.init(category: .importing, event: request.deleteData ? "removed-with-data" : "removed",
                                      detail: "\(request.torrentIDs.count) torrent(s)", succeeded: true))
        }
    }

    /// What "Move Data to Trash" removes: the items the torrent's files really live in, read from
    /// libtorrent so files renamed in the Files pane are included. Never something another
    /// torrent in the library uses, or a file that isn't the torrent's (see `TrashPlanner`).
    private func trashTargets(_ id: TorrentID) async -> [URL] {
        guard let row = store.rows[id], !row.snapshot.savePath.isEmpty else { return [] }
        let savePath = row.snapshot.savePath
        let hashes = [row.snapshot.infoHashes.v1, row.snapshot.infoHashes.v2].compactMap { $0 }
        var files = (await engine.files(id) ?? []).filter { !$0.attributes.contains(.padFile) }.map(\.path)
        if files.isEmpty { files = [row.name] }
        let neighbours = store.rows.values.filter { $0.id != id && !$0.snapshot.savePath.isEmpty }
            .map { TrashPlanner.Neighbour(savePath: $0.snapshot.savePath, topNames: [$0.name, $0.originalName]) }
        await bookmarks.accessCovering(path: savePath)
        return await Task.detached { [files] in
            TrashPlanner.targets(savePath: savePath, files: files, infoHashes: hashes, neighbours: neighbours)
        }.value
    }

    // MARK: Moving data

    func moveData(_ ids: [TorrentID], to folder: URL) {
        Task {
            _ = try? await bookmarks.remember(folder, role: .movedData)
            await engine.moveStorage(ids, to: folder.path)
        }
    }
}
