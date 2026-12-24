import Foundation
import Observation
import TorrentiaDomain

/// What the sidebar has selected.
enum SidebarSelection: Hashable, Codable, Sendable {
    case status(StatusFilter)
    case label(UUID)
    case group(UUID)
    case tracker(String)
    case smart(UUID)
}

/// One torrent row. Each row is its own observable object, so a speed change re-renders
/// only that row's cells rather than invalidating the whole table.
@MainActor @Observable
final class TorrentRow: Identifiable {
    let id: TorrentID
    private(set) var snapshot: TorrentSnapshot
    private(set) var isStalled = false
    var labelIDs: [UUID] = []
    var groupID: UUID?
    /// A name the user gave the torrent. It replaces the engine's name in the snapshot, so
    /// lists, search, sorting, notifications and the remote all show it.
    private(set) var displayName: String?
    @ObservationIgnored private var engineName: String
    @ObservationIgnored var fileNames: [String] = []
    @ObservationIgnored var trackerHosts: [String] = []

    init(snapshot: TorrentSnapshot) {
        id = snapshot.id
        self.snapshot = snapshot
        engineName = snapshot.name
    }

    func update(_ new: TorrentSnapshot, stalled: Bool) {
        engineName = new.name
        var new = new
        if let displayName { new.name = displayName }
        if new != snapshot { snapshot = new }
        if stalled != isStalled { isStalled = stalled }
        if let host = new.trackerHost, !trackerHosts.contains(host) { trackerHosts.append(host) }
    }

    func setDisplayName(_ name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty ?? true) ? nil : trimmed
        guard value != displayName else { return }
        displayName = value
        var s = snapshot
        s.name = value ?? engineName
        snapshot = s
    }

    /// The torrent's own name from its metadata, whatever the user renamed it to.
    var originalName: String { engineName }

    // Convenience accessors used by table columns (and their sort comparators).
    var name: String { snapshot.name }
    var progress: Double { snapshot.progress }
    var size: Int64 { snapshot.wantedBytes }
    var downloadRate: Int64 { snapshot.downloadRate }
    var uploadRate: Int64 { snapshot.uploadRate }
    var etaSortValue: Double { snapshot.eta ?? .greatestFiniteMagnitude }
    var ratio: Double { snapshot.ratio.isFinite ? snapshot.ratio : .greatestFiniteMagnitude }
    var addedDate: Date { snapshot.addedDate }
    var queueSortValue: Int { snapshot.queuePosition < 0 ? .max : snapshot.queuePosition }
    var statusSortValue: Int { TorrentSorter.statusRank(snapshot) }
    var peersSortValue: Int { snapshot.connectedPeers }
    var trackerSortValue: String { snapshot.trackerHost ?? "~" }
}

/// Aggregate figures for the footer.
struct Totals: Equatable {
    var count = 0
    var size: Int64 = 0
    var done: Int64 = 0
    var downloadRate: Int64 = 0
    var uploadRate: Int64 = 0
    var active = 0

    init() {}
    init<S: Sequence>(_ rows: S) where S.Element == TorrentSnapshot {
        for s in rows {
            count += 1
            size += s.wantedBytes
            done += s.wantedDoneBytes
            downloadRate += s.downloadRate
            uploadRate += s.uploadRate
            if s.isActive { active += 1 }
        }
    }
}

@MainActor @Observable
final class TorrentStore {
    private(set) var rows: [TorrentID: TorrentRow] = [:]
    /// Filtered and sorted rows for the current sidebar selection and search.
    private(set) var visibleRows: [TorrentRow] = []
    private(set) var statusCounts: [StatusFilter: Int] = [:]
    private(set) var labelCounts: [UUID: Int] = [:]
    private(set) var trackerCounts: [String: Int] = [:]
    private(set) var totals = Totals()

    var selection: Set<TorrentID> = []
    /// Labels and group for a torrent, read when its row is first created. A torrent's label is
    /// often saved a moment before its row exists (adding), so new rows look it up here.
    @ObservationIgnored var userMetadataLookup: ((TorrentID) -> TorrentUserMetadata?)?
    var sidebar: SidebarSelection = .status(.all) { didSet { if oldValue != sidebar { recompute() } } }
    var searchText = "" { didSet { if oldValue != searchText { recompute() } } }
    var sort = TorrentSortDescriptor.default { didSet { if oldValue != sort { recompute() } } }

    @ObservationIgnored var labels: [TorrentLabel] = [] { didSet { recompute() } }
    @ObservationIgnored var groups: [BandwidthGroup] = []
    @ObservationIgnored var smartFilters: [SmartFilter] = [] { didSet { recompute() } }
    @ObservationIgnored var stallPolicy = StallPolicy()
    @ObservationIgnored private var lastVolatileSort = Date.distantPast
    @ObservationIgnored private var pendingRecompute = false
    @ObservationIgnored private var lastRecompute = ContinuousClock.now - .seconds(1)
    private static let recomputeInterval: Duration = .milliseconds(100)
    @ObservationIgnored private var visibleIDs: [TorrentID] = []

    /// Re-sorting on volatile keys (speed, progress…) happens at most this often.
    static let volatileSortInterval: TimeInterval = 2

    var isEmpty: Bool { rows.isEmpty }

    var selectedRows: [TorrentRow] { selection.compactMap { rows[$0] } }
    var selectedIDs: [TorrentID] { Array(selection) }
    var selectionTotals: Totals { Totals(selection.lazy.compactMap { self.rows[$0]?.snapshot }) }

    // MARK: Applying engine updates

    /// Replaces everything (launch, or after a large change).
    func replaceAll(_ snapshots: [TorrentSnapshot], now: Date = Date()) {
        var next: [TorrentID: TorrentRow] = [:]
        for s in snapshots {
            let row = rows[s.id] ?? TorrentRow(snapshot: s)
            if rows[s.id] == nil, let meta = userMetadataLookup?(s.id) {
                row.labelIDs = meta.labelIDs; row.groupID = meta.groupID
                row.setDisplayName(meta.displayName)
            }
            row.update(s, stalled: stallPolicy.isStalled(s, now: now))
            next[s.id] = row
        }
        rows = next
        selection = selection.filter { next[$0] != nil }
        recompute()
    }

    /// Applies a batch of changed snapshots. Only rows whose values changed are touched;
    /// the visible list is recomputed only when membership, filtering or order may change.
    func apply(changed: [TorrentSnapshot], now: Date = Date()) {
        guard !changed.isEmpty else { return }
        var membershipChanged = false
        var filterMayChange = false
        for s in changed {
            if let row = rows[s.id] {
                let before = row.snapshot
                row.update(s, stalled: stallPolicy.isStalled(s, now: now))
                if before.activity != s.activity || before.name != s.name || before.hasMetadata != s.hasMetadata
                    || before.isActive != s.isActive || before.queuePosition != s.queuePosition || (before.progress >= 1) != (s.progress >= 1) {
                    filterMayChange = true
                }
            } else {
                let row = TorrentRow(snapshot: s)
                row.update(s, stalled: stallPolicy.isStalled(s, now: now))
                if let meta = userMetadataLookup?(s.id) {
                    row.labelIDs = meta.labelIDs; row.groupID = meta.groupID
                    row.setDisplayName(meta.displayName)
                }
                rows[s.id] = row
                membershipChanged = true
            }
        }
        if membershipChanged {
            scheduleRecompute()
        } else if filterMayChange {
            recompute()
        } else if sort.key.isVolatile, now.timeIntervalSince(lastVolatileSort) >= Self.volatileSortInterval {
            recompute()
        } else {
            updateTotals()
        }
    }

    func remove(_ id: TorrentID) {
        guard rows.removeValue(forKey: id) != nil else { return }
        selection.remove(id)
        scheduleRecompute()
    }

    /// Recomputes now, or shortly after the last time. Adding or removing many torrents arrives
    /// as one event per torrent; recomputing the whole library for each would freeze the window.
    private func scheduleRecompute() {
        guard !pendingRecompute else { return }
        if ContinuousClock.now - lastRecompute >= Self.recomputeInterval { recompute(); return }
        pendingRecompute = true
        Task { [weak self] in
            try? await Task.sleep(for: Self.recomputeInterval)
            guard let self, self.pendingRecompute else { return }
            self.recompute()
        }
    }

    func setUserMetadata(_ metadata: [TorrentID: TorrentUserMetadata]) {
        for (id, meta) in metadata {
            guard let row = rows[id] else { continue }
            if row.labelIDs != meta.labelIDs { row.labelIDs = meta.labelIDs }
            if row.groupID != meta.groupID { row.groupID = meta.groupID }
            row.setDisplayName(meta.displayName)
        }
        recompute()
    }

    func setFileNames(_ names: [String], for id: TorrentID) {
        rows[id]?.fileNames = names
    }

    // MARK: Filtering and sorting

    func context(for row: TorrentRow) -> TorrentFilterContext {
        TorrentFilterContext(snapshot: row.snapshot,
                             labels: labels.filter { row.labelIDs.contains($0.id) },
                             group: groups.first { $0.id == row.groupID },
                             fileNames: row.fileNames, trackerHosts: row.trackerHosts, isStalled: row.isStalled)
    }

    func matches(_ row: TorrentRow, selection: SidebarSelection, now: Date) -> Bool {
        switch selection {
        case .status(let f): f.matches(row.snapshot, isStalled: row.isStalled, now: now)
        case .label(let id): row.labelIDs.contains(id)
        case .group(let id): row.groupID == id
        case .tracker(let host): row.trackerHosts.contains(host)
        case .smart(let id): smartFilters.first { $0.id == id }?.matches(context(for: row), now: now) ?? false
        }
    }

    /// Recomputes the visible list, sidebar counts and totals. Runs on the main actor but is
    /// linear in the library size (~1 ms for 1,000 torrents).
    func recompute(now: Date = Date()) {
        defer { pendingRecompute = false; lastRecompute = .now }
        let search = TorrentSearch(searchText)
        var statusCounts: [StatusFilter: Int] = [:]
        var labelCounts: [UUID: Int] = [:]
        var trackerCounts: [String: Int] = [:]
        var visible: [TorrentRow] = []
        visible.reserveCapacity(rows.count)
        for row in rows.values {
            for f in StatusFilter.allCases where f.matches(row.snapshot, isStalled: row.isStalled, now: now) {
                statusCounts[f, default: 0] += 1
            }
            for l in row.labelIDs { labelCounts[l, default: 0] += 1 }
            for h in row.trackerHosts { trackerCounts[h, default: 0] += 1 }
            guard matches(row, selection: sidebar, now: now) else { continue }
            if !search.isEmpty && !search.matches(context(for: row)) { continue }
            visible.append(row)
        }
        let sortedIDs = TorrentSorter.sort(visible.map(\.snapshot), by: sort).map(\.id)
        if sortedIDs != visibleIDs {
            visibleIDs = sortedIDs
            visibleRows = sortedIDs.compactMap { rows[$0] }
        }
        if statusCounts != self.statusCounts { self.statusCounts = statusCounts }
        if labelCounts != self.labelCounts { self.labelCounts = labelCounts }
        if trackerCounts != self.trackerCounts { self.trackerCounts = trackerCounts }
        updateTotals()
        lastVolatileSort = now
    }

    /// Assigned only when a figure changes, so an idle library doesn't re-render the footer.
    private func updateTotals() {
        let next = Totals(visibleRows.lazy.map(\.snapshot))
        if next != totals { totals = next }
    }

    var hasActiveTorrents: Bool { rows.values.contains { $0.snapshot.isActive } }
}
