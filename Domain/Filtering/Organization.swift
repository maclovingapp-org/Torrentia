import Foundation

/// Semantic label colours. Mapped to system colours in the UI so they adapt to appearance,
/// Increase Contrast and accent settings.
public enum LabelColor: String, Sendable, Codable, CaseIterable, Identifiable {
    case gray, red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown
    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

public struct TorrentLabel: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var color: LabelColor
    public var symbolName: String
    /// Default destination for torrents added with this label (bookmark key), if any.
    public var defaultDestination: String?

    public init(id: UUID = UUID(), name: String, color: LabelColor = .blue, symbolName: String = "tag",
                defaultDestination: String? = nil) {
        self.id = id; self.name = name; self.color = color; self.symbolName = symbolName
        self.defaultDestination = defaultDestination
    }

    public static let suggestedSymbols = [
        "tag", "film", "tv", "music.note", "book", "gamecontroller", "shippingbox", "externaldrive",
        "doc.text", "photo", "star", "bolt", "leaf", "graduationcap", "hammer", "globe",
    ]
}

/// A bandwidth group shares a combined speed limit between its member torrents.
public struct BandwidthGroup: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var downloadLimit: Int   // bytes/s, 0 = unlimited
    public var uploadLimit: Int

    public init(id: UUID = UUID(), name: String, downloadLimit: Int = 0, uploadLimit: Int = 0) {
        self.id = id; self.name = name; self.downloadLimit = downloadLimit; self.uploadLimit = uploadLimit
    }

    /// Splits a group limit evenly among active members, giving idle members a small floor
    /// so they can resume without waiting a full rebalance cycle. 0 means unlimited.
    public static func distribute(limit: Int, activeMembers: Int, idleMembers: Int) -> (active: Int, idle: Int) {
        guard limit > 0 else { return (0, 0) }
        let floor = max(1024, limit / 50)
        let reservedForIdle = min(limit / 4, floor * idleMembers)
        let active = activeMembers > 0 ? max(1024, (limit - reservedForIdle) / activeMembers) : 0
        return (active, idleMembers > 0 ? max(1024, reservedForIdle / max(1, idleMembers)) : 0)
    }
}

/// Per-torrent information that the engine does not own.
public struct TorrentUserMetadata: Sendable, Codable, Hashable {
    public var labelIDs: [UUID]
    public var groupID: UUID?
    public var notes: String
    public var sourceDescription: String?      // "Magnet", "File", "RSS: <feed>" (never a raw URL)
    public var seedingLimits: SeedingLimits?   // nil = use global
    public var completionHandled: Bool
    // Added in 2.5. Every new field is optional so libraries saved by older versions decode.
    /// A name chosen by the user, shown instead of the torrent's own name.
    public var displayName: String?
    /// Where the torrent moves when it finishes, while it downloads into the unfinished folder.
    public var finalSavePath: String?
    /// Whether unfinished files of this torrent carry the ".part" suffix on disk.
    public var usesPartSuffix: Bool?
    /// Share of bandwidth when a global limit is in force (nil = normal).
    public var bandwidthPriority: BandwidthPriority?
    /// Whether this torrent's own limits apply even when the global limits are lower.
    public var ignoresGlobalLimits: Bool?
    /// The limits the user set for this torrent (bytes per second, 0 = none). Kept apart from
    /// the engine's current limits, which bandwidth groups and priorities may lower.
    public var downloadLimit: Int?
    public var uploadLimit: Int?

    public init(labelIDs: [UUID] = [], groupID: UUID? = nil, notes: String = "", sourceDescription: String? = nil,
                seedingLimits: SeedingLimits? = nil, completionHandled: Bool = false) {
        self.labelIDs = labelIDs; self.groupID = groupID; self.notes = notes
        self.sourceDescription = sourceDescription; self.seedingLimits = seedingLimits
        self.completionHandled = completionHandled
    }
}

/// Transmission-style transfer priority. libtorrent has no torrent priority, so Torrentia's
/// bandwidth balancer shares a global limit between torrents by these weights.
public enum BandwidthPriority: String, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    case low, normal, high
    public var id: String { rawValue }
    public var weight: Int {
        switch self {
        case .low: 1
        case .normal: 2
        case .high: 4
        }
    }
    public var title: String {
        switch self {
        case .low: String(localized: "Low")
        case .normal: String(localized: "Normal")
        case .high: String(localized: "High")
        }
    }
}

/// Built-in sidebar filters.
public enum StatusFilter: String, Sendable, Codable, CaseIterable, Identifiable {
    case all, downloading, seeding, completed, active, paused, queued, stalled, checking, errors, recentlyAdded
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: String(localized: "All")
        case .downloading: String(localized: "Downloading")
        case .seeding: String(localized: "Seeding")
        case .completed: String(localized: "Completed")
        case .active: String(localized: "Active")
        case .paused: String(localized: "Paused")
        case .queued: String(localized: "Queued")
        case .stalled: String(localized: "Stalled")
        case .checking: String(localized: "Checking")
        case .errors: String(localized: "Errors")
        case .recentlyAdded: String(localized: "Recently Added")
        }
    }

    public var symbolName: String {
        switch self {
        case .all: "tray.full"
        case .downloading: "arrow.down.circle"
        case .seeding: "arrow.up.circle"
        case .completed: "checkmark.circle"
        case .active: "waveform.path.ecg"
        case .paused: "pause.circle"
        case .queued: "list.number"
        case .stalled: "hourglass"
        case .checking: "checkmark.shield"
        case .errors: "exclamationmark.triangle"
        case .recentlyAdded: "clock"
        }
    }

    public func matches(_ t: TorrentSnapshot, isStalled: Bool, now: Date, recentWindow: TimeInterval = 86_400) -> Bool {
        switch self {
        case .all: true
        case .downloading: t.activity.isDownloadingLike
        case .seeding: t.activity == .seeding
        case .completed: t.hasMetadata && t.wantedBytes > 0 && t.wantedDoneBytes >= t.wantedBytes
        case .active: t.isActive
        case .paused: t.activity == .paused
        case .queued: t.activity == .queued
        case .stalled: isStalled
        case .checking: t.activity.isChecking
        case .errors: t.activity == .error || t.errorMessage != nil
        case .recentlyAdded: now.timeIntervalSince(t.addedDate) <= recentWindow
        }
    }
}

/// Everything a filter or search needs to know about one torrent.
public struct TorrentFilterContext: Sendable {
    public var snapshot: TorrentSnapshot
    public var labels: [TorrentLabel]
    public var group: BandwidthGroup?
    public var fileNames: [String]
    public var trackerHosts: [String]
    public var isStalled: Bool

    public init(snapshot: TorrentSnapshot, labels: [TorrentLabel] = [], group: BandwidthGroup? = nil,
                fileNames: [String] = [], trackerHosts: [String] = [], isStalled: Bool = false) {
        self.snapshot = snapshot; self.labels = labels; self.group = group; self.fileNames = fileNames
        self.trackerHosts = trackerHosts; self.isStalled = isStalled
    }
}

/// Free-text search across name, file names, tracker host, label, hash and destination.
/// Whitespace-separated terms must all match (AND). Prefix qualifiers narrow a term:
/// `label:`, `tracker:`, `hash:`, `file:`, `path:`.
public struct TorrentSearch: Sendable, Equatable {
    public var query: String
    public init(_ query: String) { self.query = query }

    public var isEmpty: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public func matches(_ c: TorrentFilterContext) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return true }
        return terms.allSatisfy { term in
            let lower = term.lowercased()
            func contains(_ s: String?) -> Bool {
                guard let s else { return false }
                return s.range(of: value(lower), options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            if lower.hasPrefix("label:") { return c.labels.contains { contains($0.name) } }
            if lower.hasPrefix("tracker:") { return c.trackerHosts.contains { contains($0) } }
            if lower.hasPrefix("hash:") { return contains(c.snapshot.infoHashes.v1) || contains(c.snapshot.infoHashes.v2) }
            if lower.hasPrefix("file:") { return c.fileNames.contains { contains($0) } }
            if lower.hasPrefix("path:") { return contains(c.snapshot.savePath) }
            return contains(c.snapshot.name)
                || c.fileNames.contains(where: { contains($0) })
                || c.trackerHosts.contains(where: { contains($0) })
                || c.labels.contains(where: { contains($0.name) })
                || contains(c.group?.name)
                || contains(c.snapshot.infoHashes.v1) || contains(c.snapshot.infoHashes.v2)
                || contains(c.snapshot.savePath)
        }
    }

    private func value(_ term: String) -> String {
        guard let colon = term.firstIndex(of: ":"), ["label", "tracker", "hash", "file", "path"].contains(String(term[..<colon])) else {
            return term
        }
        return String(term[term.index(after: colon)...])
    }
}

// MARK: - Smart filters

public struct SmartFilter: Sendable, Codable, Hashable, Identifiable {
    public enum Conjunction: String, Sendable, Codable, CaseIterable { case all, any }

    public var id: UUID
    public var name: String
    public var symbolName: String
    public var conjunction: Conjunction
    public var conditions: [SmartCondition]

    public init(id: UUID = UUID(), name: String, symbolName: String = "line.3.horizontal.decrease.circle",
                conjunction: Conjunction = .all, conditions: [SmartCondition]) {
        self.id = id; self.name = name; self.symbolName = symbolName; self.conjunction = conjunction
        self.conditions = conditions
    }

    public func matches(_ c: TorrentFilterContext, now: Date = Date()) -> Bool {
        guard !conditions.isEmpty else { return true }
        switch conjunction {
        case .all: return conditions.allSatisfy { $0.matches(c, now: now) }
        case .any: return conditions.contains { $0.matches(c, now: now) }
        }
    }
}

public struct SmartCondition: Sendable, Codable, Hashable, Identifiable {
    public enum Field: String, Sendable, Codable, CaseIterable {
        case name, label, tracker, savePath, status, progress, ratio, size, addedWithinDays, downloadSpeed, uploadSpeed, isPrivate
    }
    public enum Comparison: String, Sendable, Codable, CaseIterable {
        case contains, doesNotContain, equals, greaterThan, lessThan
    }

    public var id: UUID
    public var field: Field
    public var comparison: Comparison
    public var value: String

    public init(id: UUID = UUID(), field: Field, comparison: Comparison, value: String) {
        self.id = id; self.field = field; self.comparison = comparison; self.value = value
    }

    public func matches(_ c: TorrentFilterContext, now: Date) -> Bool {
        let s = c.snapshot
        switch field {
        case .name: return text(s.name)
        case .label: return collection(c.labels.map(\.name))
        case .tracker: return collection(c.trackerHosts)
        case .savePath: return text(s.savePath)
        case .status: return text(s.activity.rawValue)
        case .progress: return number(s.progress * 100)
        case .ratio: return number(s.ratio)
        case .size: return number(Double(s.wantedBytes) / 1_048_576) // MiB
        case .addedWithinDays:
            guard let days = Double(value) else { return false }
            return now.timeIntervalSince(s.addedDate) <= days * 86_400
        case .downloadSpeed: return number(Double(s.downloadRate) / 1024)  // KiB/s
        case .uploadSpeed: return number(Double(s.uploadRate) / 1024)
        case .isPrivate: return (value.lowercased() == "true" || value == "1") == s.isPrivate
        }
    }

    /// Collection semantics: "does not contain" means no element contains the value;
    /// every other comparison succeeds when any element satisfies it.
    private func collection(_ values: [String]) -> Bool {
        if comparison == .doesNotContain { return !values.contains { $0.localizedCaseInsensitiveContains(value) } }
        return values.contains { text($0) }
    }

    private func text(_ subject: String) -> Bool {
        switch comparison {
        case .contains: subject.localizedCaseInsensitiveContains(value)
        case .doesNotContain: !subject.localizedCaseInsensitiveContains(value)
        case .equals: subject.compare(value, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        case .greaterThan: subject.localizedStandardCompare(value) == .orderedDescending
        case .lessThan: subject.localizedStandardCompare(value) == .orderedAscending
        }
    }

    private func number(_ subject: Double) -> Bool {
        guard let target = Double(value.replacingOccurrences(of: ",", with: ".")) else { return false }
        switch comparison {
        case .greaterThan: return subject > target
        case .lessThan: return subject < target
        case .equals: return abs(subject - target) < 0.0001
        case .contains, .doesNotContain: return false
        }
    }
}

// MARK: - Sorting

public enum TorrentSortKey: String, Sendable, Codable, CaseIterable, Identifiable {
    case name, status, progress, size, eta, ratio, addedDate, activity, downloadSpeed, uploadSpeed, queue, tracker
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .status: String(localized: "Status")
        case .progress: String(localized: "Progress")
        case .size: String(localized: "Size")
        case .eta: String(localized: "Time Remaining")
        case .ratio: String(localized: "Ratio")
        case .addedDate: String(localized: "Date Added")
        case .activity: String(localized: "Last Activity")
        case .downloadSpeed: String(localized: "Download Speed")
        case .uploadSpeed: String(localized: "Upload Speed")
        case .queue: String(localized: "Queue Position")
        case .tracker: String(localized: "Tracker")
        }
    }

    /// Keys whose value changes every refresh; the list re-sorts on a slower cadence for these.
    public var isVolatile: Bool {
        switch self {
        case .progress, .eta, .ratio, .activity, .downloadSpeed, .uploadSpeed, .status: true
        default: false
        }
    }
}

public struct TorrentSortDescriptor: Sendable, Codable, Hashable {
    public var key: TorrentSortKey
    public var ascending: Bool
    public init(key: TorrentSortKey, ascending: Bool) { self.key = key; self.ascending = ascending }
    public static let `default` = TorrentSortDescriptor(key: .queue, ascending: true)
}

public enum TorrentSorter {
    /// Deterministic ordering: ties fall back to name, then id, so rows never jitter.
    public static func sort(_ items: [TorrentSnapshot], by d: TorrentSortDescriptor) -> [TorrentSnapshot] {
        items.sorted { a, b in
            let r = compare(a, b, key: d.key)
            if r != .orderedSame { return d.ascending ? r == .orderedAscending : r == .orderedDescending }
            let n = a.name.localizedStandardCompare(b.name)
            if n != .orderedSame { return n == .orderedAscending }
            return a.id < b.id
        }
    }

    static func compare(_ a: TorrentSnapshot, _ b: TorrentSnapshot, key: TorrentSortKey) -> ComparisonResult {
        func cmp<T: Comparable>(_ x: T, _ y: T) -> ComparisonResult { x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame) }
        switch key {
        case .name: return a.name.localizedStandardCompare(b.name)
        case .status: return cmp(statusRank(a), statusRank(b))
        case .progress: return cmp(a.progress, b.progress)
        case .size: return cmp(a.wantedBytes, b.wantedBytes)
        case .eta: return cmp(a.eta ?? .greatestFiniteMagnitude, b.eta ?? .greatestFiniteMagnitude)
        case .ratio: return cmp(a.ratio.isInfinite ? Double.greatestFiniteMagnitude : a.ratio,
                                b.ratio.isInfinite ? Double.greatestFiniteMagnitude : b.ratio)
        case .addedDate: return cmp(a.addedDate, b.addedDate)
        case .activity:
            let la = max(a.lastDownloadDate ?? .distantPast, a.lastUploadDate ?? .distantPast)
            let lb = max(b.lastDownloadDate ?? .distantPast, b.lastUploadDate ?? .distantPast)
            return cmp(la, lb)
        case .downloadSpeed: return cmp(a.downloadRate, b.downloadRate)
        case .uploadSpeed: return cmp(a.uploadRate, b.uploadRate)
        case .queue:
            // Queued/downloading torrents first in queue order, then everything else.
            let qa = a.queuePosition < 0 ? Int.max : a.queuePosition
            let qb = b.queuePosition < 0 ? Int.max : b.queuePosition
            return cmp(qa, qb)
        case .tracker:
            // Torrents without a tracker sort after those with one. (A "~" sentinel doesn't do
            // this: localized comparison orders symbols before letters.)
            switch (a.trackerHost, b.trackerHost) {
            case let (x?, y?): return x.localizedStandardCompare(y)
            case (nil, nil): return .orderedSame
            case (nil, _): return .orderedDescending
            case (_, nil): return .orderedAscending
            }
        }
    }

    public static func statusRank(_ t: TorrentSnapshot) -> Int {
        switch t.activity {
        case .error: 0
        case .downloading: 1
        case .downloadingMetadata: 2
        case .checkingFiles, .checkingResumeData: 3
        case .movingStorage: 4
        case .queued: 5
        case .seeding: 6
        case .finished: 7
        case .paused: 8
        }
    }
}
