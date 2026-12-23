import Foundation

/// Limits that end seeding. Any nil limit is disabled.
public struct SeedingLimits: Sendable, Codable, Hashable {
    public enum Action: String, Sendable, Codable, CaseIterable, Identifiable {
        case pause, remove
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .pause: String(localized: "Pause torrent")
            case .remove: String(localized: "Remove torrent (keep files)")
            }
        }
    }

    public var ratio: Double?
    /// Total seeding time, in minutes.
    public var seedingMinutes: Int?
    /// Minutes without any upload while seeding.
    public var idleMinutes: Int?
    public var action: Action

    public init(ratio: Double? = nil, seedingMinutes: Int? = nil, idleMinutes: Int? = nil, action: Action = .pause) {
        self.ratio = ratio; self.seedingMinutes = seedingMinutes; self.idleMinutes = idleMinutes; self.action = action
    }

    public static let none = SeedingLimits()
    public var isEnabled: Bool { ratio != nil || seedingMinutes != nil || idleMinutes != nil }
}

public struct SeedingDecision: Sendable, Equatable {
    public enum Reason: String, Sendable, Equatable { case ratio, seedingTime, idle }
    public var action: SeedingLimits.Action
    public var reason: Reason
}

public enum SeedingPolicy {
    /// Decides whether a torrent has reached a seeding limit. Per-torrent limits replace the
    /// global limits entirely (so a torrent can opt out by setting `.none`).
    public static func evaluate(_ t: TorrentSnapshot, global: SeedingLimits, override: SeedingLimits?,
                                now: Date) -> SeedingDecision? {
        let limits = override ?? global
        guard limits.isEnabled, t.activity == .seeding || t.activity == .finished,
              !t.isPaused, t.hasMetadata else { return nil }
        if let ratio = limits.ratio, ratio >= 0, t.ratio >= ratio {
            return SeedingDecision(action: limits.action, reason: .ratio)
        }
        if let minutes = limits.seedingMinutes, minutes >= 0, t.seedingDuration >= Double(minutes) * 60 {
            return SeedingDecision(action: limits.action, reason: .seedingTime)
        }
        if let idle = limits.idleMinutes, idle > 0 {
            // Idle is measured from the last upload, or from when seeding began if never uploaded.
            let seedingStart = now.addingTimeInterval(-t.seedingDuration)
            let lastActivity = max(t.lastUploadDate ?? .distantPast, seedingStart)
            if now.timeIntervalSince(lastActivity) >= Double(idle) * 60, t.uploadRate == 0 {
                return SeedingDecision(action: limits.action, reason: .idle)
            }
        }
        return nil
    }
}

/// Decides whether a downloading torrent is stalled.
public struct StallPolicy: Sendable, Codable, Hashable {
    /// Rate below which a download counts as not progressing (bytes/s).
    public var minimumRate: Int64
    /// How long a torrent must be below the rate before it is marked stalled (seconds).
    public var threshold: TimeInterval

    public init(minimumRate: Int64 = 1024, threshold: TimeInterval = 300) {
        self.minimumRate = minimumRate; self.threshold = threshold
    }

    public func isStalled(_ t: TorrentSnapshot, now: Date) -> Bool {
        guard t.activity == .downloading || t.activity == .downloadingMetadata, !t.isPaused else { return false }
        guard t.downloadRate < minimumRate else { return false }
        if let last = t.lastDownloadDate {
            return now.timeIntervalSince(last) >= threshold
        }
        // Never received data: stalled once it has been active long enough.
        return t.activeDuration >= threshold
    }
}

/// Pauses downloads before a volume fills up.
public struct DiskPressurePolicy: Sendable, Codable, Hashable {
    public var isEnabled: Bool
    /// Minimum free space to keep, in bytes.
    public var minimumFreeBytes: Int64

    public init(isEnabled: Bool = true, minimumFreeBytes: Int64 = 2 * 1_073_741_824) {
        self.isEnabled = isEnabled; self.minimumFreeBytes = minimumFreeBytes
    }

    public func shouldPauseDownloads(freeBytes: Int64) -> Bool { isEnabled && freeBytes < minimumFreeBytes }

    /// Space check for the Add sheet: returns the shortfall in bytes, or nil if it fits.
    public static func shortfall(required: Int64, alreadyOnDisk: Int64 = 0, freeBytes: Int64, reserve: Int64) -> Int64? {
        let needed = max(0, required - alreadyOnDisk) + reserve
        return needed > freeBytes ? needed - freeBytes : nil
    }
}

// MARK: - Queue

public enum QueueMove: String, Sendable, CaseIterable {
    case top, up, down, bottom
}

public enum QueuePlanner {
    /// Returns the order in which per-torrent queue operations must be applied so a
    /// multi-selection keeps its relative order. Torrents not in the queue (position < 0) are skipped.
    public static func applicationOrder(for move: QueueMove, positions: [TorrentID: Int]) -> [TorrentID] {
        let queued = positions.filter { $0.value >= 0 }
        switch move {
        case .up, .bottom:
            // Moving up: process from the front so earlier items don't block later ones.
            // Moving to bottom: process from the front so the first selected ends up above the next.
            return queued.sorted { $0.value < $1.value }.map(\.key)
        case .down, .top:
            return queued.sorted { $0.value > $1.value }.map(\.key)
        }
    }

    /// Computes the queue after a move. A selected item never jumps over another selected item,
    /// so a contiguous selection moves as a block and keeps its internal order. The engine
    /// applies the result with absolute queue positions.
    public static func simulate(_ move: QueueMove, selected: Set<TorrentID>, queue: [TorrentID]) -> [TorrentID] {
        var result = queue
        let positions = Dictionary(uniqueKeysWithValues: queue.enumerated().map { ($1, $0) })
        let order = applicationOrder(for: move, positions: positions.filter { selected.contains($0.key) })
        for id in order {
            guard let i = result.firstIndex(of: id) else { continue }
            switch move {
            case .up:
                if i > 0, !selected.contains(result[i - 1]) { result.swapAt(i, i - 1) }
            case .down:
                if i < result.count - 1, !selected.contains(result[i + 1]) { result.swapAt(i, i + 1) }
            case .top:
                result.remove(at: i); result.insert(id, at: 0)
            case .bottom:
                result.remove(at: i); result.append(id)
            }
        }
        return result
    }
}
