import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Engine snapshot diffing")
struct SnapshotDiffTests {
    private let a = Sample.snapshot(Sample.id("a"), name: "A")
    private let b = Sample.snapshot(Sample.id("b"), name: "B")
    private let c = Sample.snapshot(Sample.id("c"), name: "C")
    private let d = Sample.snapshot(Sample.id("d"), name: "D")

    private func changed(_ s: TorrentSnapshot, progress: Double = 0.5) -> TorrentSnapshot {
        var copy = s; copy.progress = progress; return copy
    }

    private func dict(_ items: TorrentSnapshot...) -> [TorrentID: TorrentSnapshot] {
        Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    }

    // MARK: between

    @Test("Full comparison reports inserted, updated and removed; unchanged is ignored")
    func between() {
        let diff = SnapshotDiff.between(old: dict(a, b, c), new: [a, changed(b), d])
        #expect(diff.inserted == [d])
        #expect(diff.updated == [changed(b)])
        #expect(diff.removed == [c.id])
        #expect(diff.changesMembership)
        #expect(!diff.isEmpty)
    }

    @Test("Removed ids are sorted")
    func removedSorted() {
        let diff = SnapshotDiff.between(old: dict(d, b, c, a), new: [])
        #expect(diff.removed == [a.id, b.id, c.id, d.id])
    }

    @Test("Identical sets produce an empty diff")
    func identical() {
        let diff = SnapshotDiff.between(old: dict(a, b), new: [b, a])
        #expect(diff.isEmpty)
        #expect(!diff.changesMembership)
        #expect(SnapshotDiff.between(old: [:], new: []).isEmpty)
    }

    @Test("Value-only changes don't change membership")
    func updatesOnly() {
        let diff = SnapshotDiff.between(old: dict(a), new: [changed(a)])
        #expect(!diff.changesMembership)
        #expect(diff.updated.count == 1)
    }

    // MARK: applying

    @Test("Partial update classifies changed torrents and filters removals")
    func applying() {
        let diff = SnapshotDiff.applying(changed: [changed(a), d, changed(c), b],
                                         removed: [c.id, Sample.id("e")], to: dict(a, b, c))
        #expect(diff.updated == [changed(a)])      // b is unchanged, c is being removed
        #expect(diff.inserted == [d])
        #expect(diff.removed == [c.id])             // e was never known
    }

    // MARK: merge

    @Test("Insert then update stays an insert with the newest value")
    func insertThenUpdate() {
        var diff = SnapshotDiff(inserted: [a])
        diff.merge(SnapshotDiff(updated: [changed(a)]))
        #expect(diff.inserted == [changed(a)])
        #expect(diff.updated.isEmpty)
        #expect(diff.removed.isEmpty)
    }

    @Test("Insert then remove cancels out")
    func insertThenRemove() {
        var diff = SnapshotDiff(inserted: [a, b])
        diff.merge(SnapshotDiff(removed: [a.id]))
        #expect(diff.inserted == [b])
        #expect(diff.removed.isEmpty)
    }

    @Test("Remove then re-insert becomes an update")
    func removeThenInsert() {
        var diff = SnapshotDiff(removed: [a.id, b.id])
        diff.merge(SnapshotDiff(inserted: [changed(a)]))
        #expect(diff.removed == [b.id])
        #expect(diff.updated == [changed(a)])
        #expect(diff.inserted.isEmpty)
    }

    @Test("Update then remove becomes a removal")
    func updateThenRemove() {
        var diff = SnapshotDiff(updated: [a, b])
        diff.merge(SnapshotDiff(removed: [a.id]))
        #expect(diff.updated == [b])
        #expect(diff.removed == [a.id])
    }

    @Test("Later updates replace earlier ones; results are sorted and duplicate-free")
    func coalescing() {
        var diff = SnapshotDiff(inserted: [d], updated: [c], removed: [b.id])
        diff.merge(SnapshotDiff(inserted: [a], updated: [changed(c, progress: 0.9)], removed: [b.id]))
        #expect(diff.inserted == [a, d])
        #expect(diff.updated == [changed(c, progress: 0.9)])
        #expect(diff.removed == [b.id])
    }

    @Test("Merging an empty diff changes nothing; merging into empty adopts the later diff")
    func emptyMerges() {
        var diff = SnapshotDiff(inserted: [a], updated: [b], removed: [c.id])
        let before = diff
        diff.merge(SnapshotDiff())
        #expect(diff == before)

        var empty = SnapshotDiff()
        empty.merge(before)
        #expect(empty == before)
    }

    @Test("Applying merged batches equals one full comparison")
    func mergeMatchesFullDiff() {
        let start = dict(a, b, c)
        let step1 = SnapshotDiff.applying(changed: [changed(a), d], removed: [b.id], to: start)
        var afterStep1 = start
        afterStep1[a.id] = changed(a); afterStep1[d.id] = d; afterStep1[b.id] = nil
        let step2 = SnapshotDiff.applying(changed: [changed(d)], removed: [c.id], to: afterStep1)

        var merged = step1
        merged.merge(step2)
        let full = SnapshotDiff.between(old: start, new: [changed(a), changed(d)])
        #expect(merged.inserted == full.inserted)
        #expect(merged.updated == full.updated)
        #expect(merged.removed == full.removed)
    }
}
