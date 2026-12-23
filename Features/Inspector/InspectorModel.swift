import Foundation
import Observation
import TorrentiaDomain
import TorrentiaEngine

/// Loads details for the selected torrent lazily: only the visible tab's data, only while
/// the inspector is shown, at a modest cadence. Nothing is fetched for other torrents.
@MainActor @Observable
final class InspectorModel {
    private(set) var torrentID: TorrentID?
    private(set) var metadata: TorrentMetadata?
    private(set) var files: [FileStatus] = []
    private(set) var peers: [PeerSnapshot] = []
    private(set) var trackers: [TrackerStatus] = []
    private(set) var pieces: PieceMap?
    private(set) var webSeeds: [String] = []
    private(set) var detailed: TorrentSnapshot?
    private(set) var fileTree: FileTreeModel?
    private(set) var rateHistory: [SpeedSample] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var tab: InspectorTab = .overview

    func bind(_ id: TorrentID?, tab: InspectorTab, app: AppModel) {
        let changed = id != torrentID
        self.tab = tab
        if changed {
            torrentID = id
            metadata = nil; files = []; peers = []; trackers = []; pieces = nil; webSeeds = []; detailed = nil
            fileTree = nil; rateHistory = []
        }
        task?.cancel()
        guard let id else { return }
        task = Task { [weak self] in
            await self?.loadStatic(id, app: app)
            while !Task.isCancelled {
                // A hidden or fully covered window shows nothing, so it isn't refreshed.
                if app.isWindowVisible { await self?.refresh(id, app: app) }
                try? await Task.sleep(for: .milliseconds(app.isWindowVisible ? 1500 : 5000), tolerance: .milliseconds(250))
            }
        }
    }

    /// The freshest snapshot for `row`. Right after stepping to another torrent `detailed` still
    /// belongs to the last one, so it's used only for its own row. It comes straight from the
    /// engine, so it also takes the row's name, which may be one the user chose.
    func snapshot(for row: TorrentRow) -> TorrentSnapshot {
        guard var s = detailed, s.id == row.id else { return row.snapshot }
        if s.name != row.name { s.name = row.name }
        return s
    }

    func stop() { task?.cancel(); task = nil }

    private func loadStatic(_ id: TorrentID, app: AppModel) async {
        if let meta = await app.engine.metadata(id) {
            guard isCurrent(id) else { return }
            metadata = meta
            if fileTree == nil {
                fileTree = FileTreeModel(entries: meta.files.filter { !$0.attributes.contains(.padFile) }
                    .map { .init(index: $0.index, path: $0.path, size: $0.size) })
            }
        }
    }

    /// Polled values are assigned only when they differ, so an idle or paused torrent doesn't
    /// re-render the inspector on every tick.
    private func refresh(_ id: TorrentID, app: AppModel) async {
        let engine = app.engine
        if metadata == nil { await loadStatic(id, app: app) }
        // The side column shows progress and speed on every tab, so the snapshot and the speed
        // history stay current whichever tab is open.
        let s = await engine.snapshot(id)
        guard isCurrent(id) else { return }
        if s != detailed { detailed = s }
        if let s {
            rateHistory.append(SpeedSample(date: Date(), download: s.downloadRate, upload: s.uploadRate))
            if rateHistory.count > 400 { rateHistory.removeFirst(rateHistory.count - 400) }
        }
        switch tab {
        case .overview, .options, .activity:
            break
        case .files:
            let f = await engine.files(id) ?? []
            guard isCurrent(id) else { return }
            if f != files { files = f }
        case .peers:
            let p = (await engine.peers(id) ?? []).sorted { ($0.downloadRate + $0.uploadRate, $0.endpoint) > ($1.downloadRate + $1.uploadRate, $1.endpoint) }
            guard isCurrent(id) else { return }
            if p != peers { peers = p }
        case .trackers:
            let t = await engine.trackers(id) ?? []
            guard isCurrent(id) else { return }
            if t != trackers { trackers = t }
            let w = await engine.webSeeds(id)
            guard isCurrent(id) else { return }
            if w != webSeeds { webSeeds = w }
        case .pieces:
            let p = await engine.pieceMap(id)
            guard isCurrent(id) else { return }
            if p != pieces { pieces = p }
            let f = await engine.files(id) ?? files
            guard isCurrent(id) else { return }
            if f != files { files = f }
        }
    }

    /// False once the screen has moved to another torrent (or closed) while a load was in flight.
    private func isCurrent(_ id: TorrentID) -> Bool { !Task.isCancelled && torrentID == id }

    func reload(app: AppModel) {
        guard let id = torrentID else { return }
        bind(id, tab: tab, app: app)
    }
}
