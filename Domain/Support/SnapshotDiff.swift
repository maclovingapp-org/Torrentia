import Foundation

/// The difference between two sets of torrent snapshots. The UI applies a diff in one
/// batch so SwiftUI only invalidates rows whose data actually changed.
public struct SnapshotDiff: Sendable, Equatable {
    public var inserted: [TorrentSnapshot]
    public var updated: [TorrentSnapshot]
    public var removed: [TorrentID]

    public var isEmpty: Bool { inserted.isEmpty && updated.isEmpty && removed.isEmpty }
    /// True when the set of torrents changed (not merely their values).
    public var changesMembership: Bool { !inserted.isEmpty || !removed.isEmpty }

    public init(inserted: [TorrentSnapshot] = [], updated: [TorrentSnapshot] = [], removed: [TorrentID] = []) {
        self.inserted = inserted; self.updated = updated; self.removed = removed
    }

    /// Full comparison: `new` is the complete current set.
    public static func between(old: [TorrentID: TorrentSnapshot], new: [TorrentSnapshot]) -> SnapshotDiff {
        var diff = SnapshotDiff()
        var seen = Set<TorrentID>()
        seen.reserveCapacity(new.count)
        for snapshot in new {
            seen.insert(snapshot.id)
            if let previous = old[snapshot.id] {
                if previous != snapshot { diff.updated.append(snapshot) }
            } else {
                diff.inserted.append(snapshot)
            }
        }
        for id in old.keys where !seen.contains(id) { diff.removed.append(id) }
        diff.removed.sort()
        return diff
    }

    /// Partial update: `changed` contains only torrents the engine reported as changed.
    public static func applying(changed: [TorrentSnapshot], removed: Set<TorrentID>, to old: [TorrentID: TorrentSnapshot]) -> SnapshotDiff {
        var diff = SnapshotDiff()
        for snapshot in changed where !removed.contains(snapshot.id) {
            if let previous = old[snapshot.id] {
                if previous != snapshot { diff.updated.append(snapshot) }
            } else {
                diff.inserted.append(snapshot)
            }
        }
        diff.removed = removed.filter { old[$0] != nil }.sorted()
        return diff
    }

    /// Merges a later diff into this one, so several engine batches can be coalesced into a
    /// single UI update.
    public mutating func merge(_ later: SnapshotDiff) {
        let laterRemoved = Set(later.removed)
        var insertedByID = Dictionary(uniqueKeysWithValues: inserted.map { ($0.id, $0) })
        var updatedByID = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
        for id in laterRemoved {
            if insertedByID.removeValue(forKey: id) == nil { updatedByID.removeValue(forKey: id); removed.append(id) }
        }
        for s in later.inserted {
            if removed.contains(s.id) { removed.removeAll { $0 == s.id }; updatedByID[s.id] = s } else { insertedByID[s.id] = s }
        }
        for s in later.updated {
            if insertedByID[s.id] != nil { insertedByID[s.id] = s } else { updatedByID[s.id] = s }
        }
        inserted = insertedByID.values.sorted { $0.id < $1.id }
        updated = updatedByID.values.sorted { $0.id < $1.id }
        removed = Array(Set(removed)).sorted()
    }
}
