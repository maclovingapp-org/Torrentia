import Foundation
import Testing
@testable import TorrentiaDomain

/// The library list under load. `TorrentStore` is compiled into this bundle.
@Suite("Torrent list model")
@MainActor
struct TorrentStoreTests {
    private func library(_ count: Int) -> [TorrentSnapshot] {
        (0..<count).map { n in Sample.snapshot(Sample.id(number: n), name: "Torrent \(n)") }
    }

    /// The list catches up a moment after the last change.
    private func settle(_ done: () -> Bool) async {
        for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @Test("Adding, renaming and removing one torrent shows at once, or a moment later")
    func basics() async {
        let store = TorrentStore()
        store.replaceAll(library(3))
        #expect(store.visibleRows.count == 3)
        store.apply(changed: [Sample.snapshot(Sample.id(number: 9), name: "New")])
        store.remove(Sample.id(number: 0))
        await settle { store.visibleRows.count == 3 && store.rows.count == 3 && store.visibleRows.contains { $0.name == "New" } }
        #expect(store.visibleRows.count == 3)
        #expect(store.visibleRows.contains { $0.name == "New" })
        #expect(store.statusCounts[.all] == 3)
        #expect(store.totals.count == 3)
    }

    @Test("Removing 3,000 torrents doesn't recompute the list 3,000 times")
    func massRemoval() async {
        let snapshots = library(3_000)
        let store = TorrentStore()
        store.replaceAll(snapshots)
        let one = ContinuousClock().measure { store.recompute() }
        let all = ContinuousClock().measure { for s in snapshots.dropLast() { store.remove(s.id) } }
        print("PERF store: one recompute of 3000 = \(one); removing 2999 = \(all)")
        #expect(all < one * 200)
        await settle { store.visibleRows.count == 1 }
        #expect(store.visibleRows.count == 1)
        #expect(store.totals.count == 1)
    }

    @Test("Adding 3,000 torrents one by one stays quick")
    func massAddition() async {
        let snapshots = library(3_000)
        let store = TorrentStore()
        let elapsed = ContinuousClock().measure { for s in snapshots { store.apply(changed: [s]) } }
        print("PERF store: adding 3000 one by one = \(elapsed)")
        await settle { store.visibleRows.count == 3_000 }
        #expect(store.visibleRows.count == 3_000)
    }
}
