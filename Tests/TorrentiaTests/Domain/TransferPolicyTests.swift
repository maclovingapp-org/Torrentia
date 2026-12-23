import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Seeding limits")
struct SeedingPolicyTests {
    private let now = Sample.date(2024, 6, 1, 12)

    /// A seeding torrent with ratio `uploaded / 100`, seeding for `seedingMinutes`.
    private func seeding(uploaded: Int64 = 0, seedingMinutes: Double = 0, lastUploadMinutesAgo: Double? = nil,
                         activity: TorrentActivity = .seeding, configure: (inout TorrentSnapshot) -> Void = { _ in }) -> TorrentSnapshot {
        Sample.snapshot(activity: activity) {
            $0.allTimeDownloaded = 100; $0.wantedBytes = 100; $0.wantedDoneBytes = 100
            $0.allTimeUploaded = uploaded
            $0.seedingDuration = seedingMinutes * 60
            $0.lastUploadDate = lastUploadMinutesAgo.map { now.addingTimeInterval(-$0 * 60) }
            configure(&$0)
        }
    }

    @Test("Reaching the ratio limit triggers the configured action")
    func ratioReached() {
        let limits = SeedingLimits(ratio: 1.5, action: .remove)
        #expect(SeedingPolicy.evaluate(seeding(uploaded: 150), global: limits, override: nil, now: now)
                == SeedingDecision(action: .remove, reason: .ratio))
        #expect(SeedingPolicy.evaluate(seeding(uploaded: 200), global: limits, override: nil, now: now)?.reason == .ratio)
        #expect(SeedingPolicy.evaluate(seeding(uploaded: 149), global: limits, override: nil, now: now) == nil)
    }

    @Test("An infinite ratio satisfies any ratio limit; a zero limit is immediate")
    func infiniteAndZeroRatio() {
        let fromNothing = Sample.snapshot(activity: .seeding) { $0.allTimeUploaded = 10 }
        #expect(fromNothing.ratio == .infinity)
        #expect(SeedingPolicy.evaluate(fromNothing, global: SeedingLimits(ratio: 1_000), override: nil, now: now)?.reason == .ratio)
        #expect(SeedingPolicy.evaluate(seeding(), global: SeedingLimits(ratio: 0), override: nil, now: now)?.reason == .ratio)
        // Negative limits are ignored rather than treated as "always".
        #expect(SeedingPolicy.evaluate(seeding(uploaded: 500), global: SeedingLimits(ratio: -1), override: nil, now: now) == nil)
    }

    @Test("Seeding time limit is inclusive")
    func seedingTime() {
        let limits = SeedingLimits(seedingMinutes: 60)
        #expect(SeedingPolicy.evaluate(seeding(seedingMinutes: 60), global: limits, override: nil, now: now)?.reason == .seedingTime)
        #expect(SeedingPolicy.evaluate(seeding(seedingMinutes: 59.99), global: limits, override: nil, now: now) == nil)
    }

    @Test("Ratio takes precedence when several limits are reached")
    func precedence() {
        let limits = SeedingLimits(ratio: 1, seedingMinutes: 1, idleMinutes: 1)
        #expect(SeedingPolicy.evaluate(seeding(uploaded: 100, seedingMinutes: 120), global: limits, override: nil, now: now)?.reason == .ratio)
        #expect(SeedingPolicy.evaluate(seeding(uploaded: 0, seedingMinutes: 120), global: limits, override: nil, now: now)?.reason == .seedingTime)
    }

    @Test("Idle when never uploaded is measured from when seeding began")
    func idleNeverUploaded() {
        let limits = SeedingLimits(idleMinutes: 30)
        #expect(SeedingPolicy.evaluate(seeding(seedingMinutes: 30), global: limits, override: nil, now: now)?.reason == .idle)
        #expect(SeedingPolicy.evaluate(seeding(seedingMinutes: 10), global: limits, override: nil, now: now) == nil)
    }

    @Test("Idle after uploading is measured from the last upload")
    func idleSinceLastUpload() {
        let limits = SeedingLimits(idleMinutes: 30)
        #expect(SeedingPolicy.evaluate(seeding(seedingMinutes: 600, lastUploadMinutesAgo: 31), global: limits, override: nil, now: now)?.reason == .idle)
        #expect(SeedingPolicy.evaluate(seeding(seedingMinutes: 600, lastUploadMinutesAgo: 10), global: limits, override: nil, now: now) == nil)
        // An upload older than the seeding start doesn't make the torrent idle sooner.
        #expect(SeedingPolicy.evaluate(seeding(seedingMinutes: 10, lastUploadMinutesAgo: 600), global: limits, override: nil, now: now) == nil)
    }

    @Test("A torrent that is uploading right now is not idle")
    func idleButUploading() {
        let limits = SeedingLimits(idleMinutes: 30)
        let busy = seeding(seedingMinutes: 600, lastUploadMinutesAgo: 60) { $0.uploadRate = 1 }
        #expect(SeedingPolicy.evaluate(busy, global: limits, override: nil, now: now) == nil)
        #expect(SeedingPolicy.evaluate(seeding(seedingMinutes: 600), global: SeedingLimits(idleMinutes: 0), override: nil, now: now) == nil)
    }

    @Test("A per-torrent override replaces the global limits entirely")
    func override() {
        let global = SeedingLimits(ratio: 1, action: .pause)
        let reached = seeding(uploaded: 200)
        #expect(SeedingPolicy.evaluate(reached, global: global, override: SeedingLimits.none, now: now) == nil)
        #expect(SeedingPolicy.evaluate(reached, global: global, override: SeedingLimits(ratio: 5), now: now) == nil)
        #expect(SeedingPolicy.evaluate(reached, global: global, override: SeedingLimits(ratio: 2, action: .remove), now: now)
                == SeedingDecision(action: .remove, reason: .ratio))
        // An override applies even when the global limits are disabled.
        #expect(SeedingPolicy.evaluate(reached, global: SeedingLimits.none, override: SeedingLimits(ratio: 1), now: now)?.reason == .ratio)
        #expect(SeedingPolicy.evaluate(reached, global: SeedingLimits.none, override: nil, now: now) == nil)
    }

    @Test("Only unpaused, finished or seeding torrents with metadata are considered", arguments: TorrentActivity.allCases)
    func activities(activity: TorrentActivity) {
        let limits = SeedingLimits(ratio: 0)
        let decision = SeedingPolicy.evaluate(seeding(activity: activity), global: limits, override: nil, now: now)
        #expect((decision != nil) == (activity == .seeding || activity == .finished))
    }

    @Test("Paused or metadata-less torrents are ignored")
    func ignored() {
        let limits = SeedingLimits(ratio: 0)
        #expect(SeedingPolicy.evaluate(seeding { $0.isPaused = true }, global: limits, override: nil, now: now) == nil)
        #expect(SeedingPolicy.evaluate(seeding { $0.hasMetadata = false }, global: limits, override: nil, now: now) == nil)
    }

    @Test("Limits report whether any are enabled")
    func isEnabled() {
        #expect(!SeedingLimits.none.isEnabled)
        #expect(SeedingLimits(ratio: 1).isEnabled)
        #expect(SeedingLimits(seedingMinutes: 1).isEnabled)
        #expect(SeedingLimits(idleMinutes: 1).isEnabled)
        for action in SeedingLimits.Action.allCases { #expect(!action.title.isEmpty) }
    }
}

@Suite("Stall detection")
struct StallPolicyTests {
    private let now = Sample.date(2024, 6, 1, 12)
    private let policy = StallPolicy()   // 1 KiB/s for 5 minutes

    private func downloading(rate: Int64 = 0, lastDownloadSecondsAgo: TimeInterval? = nil, active: TimeInterval = 0,
                             activity: TorrentActivity = .downloading) -> TorrentSnapshot {
        Sample.snapshot(activity: activity) {
            $0.downloadRate = rate
            $0.lastDownloadDate = lastDownloadSecondsAgo.map { now.addingTimeInterval(-$0) }
            $0.activeDuration = active
        }
    }

    @Test("Never downloaded: stalled once active for the threshold")
    func neverDownloaded() {
        #expect(policy.isStalled(downloading(active: 300), now: now))
        #expect(!policy.isStalled(downloading(active: 299), now: now))
    }

    @Test("Last download older than the threshold is stalled, recent is not")
    func lastDownload() {
        #expect(policy.isStalled(downloading(lastDownloadSecondsAgo: 300, active: 10_000), now: now))
        #expect(!policy.isStalled(downloading(lastDownloadSecondsAgo: 299, active: 10_000), now: now))
        // The last-download date wins over a long active duration.
        #expect(!policy.isStalled(downloading(lastDownloadSecondsAgo: 5, active: 99_999), now: now))
    }

    @Test("Downloading at or above the minimum rate is never stalled")
    func rateThreshold() {
        #expect(!policy.isStalled(downloading(rate: 1024, lastDownloadSecondsAgo: 9_999), now: now))
        #expect(policy.isStalled(downloading(rate: 1023, lastDownloadSecondsAgo: 9_999), now: now))
    }

    @Test("Only unpaused downloads can stall", arguments: TorrentActivity.allCases)
    func activities(activity: TorrentActivity) {
        let stalled = policy.isStalled(downloading(active: 1_000, activity: activity), now: now)
        #expect(stalled == (activity == .downloading || activity == .downloadingMetadata))
    }

    @Test("Paused flag suppresses stall detection")
    func paused() {
        var t = downloading(active: 1_000)
        t.isPaused = true
        #expect(!policy.isStalled(t, now: now))
    }

    @Test("Custom thresholds are honoured")
    func custom() {
        let strict = StallPolicy(minimumRate: 100_000, threshold: 10)
        #expect(strict.isStalled(downloading(rate: 50_000, lastDownloadSecondsAgo: 10), now: now))
        #expect(!strict.isStalled(downloading(rate: 100_000, lastDownloadSecondsAgo: 10), now: now))
    }
}

@Suite("Disk pressure")
struct DiskPressurePolicyTests {
    @Test("Pauses strictly below the minimum free space when enabled")
    func shouldPause() {
        let policy = DiskPressurePolicy(isEnabled: true, minimumFreeBytes: 1_000)
        #expect(policy.shouldPauseDownloads(freeBytes: 999))
        #expect(!policy.shouldPauseDownloads(freeBytes: 1_000))
        #expect(policy.shouldPauseDownloads(freeBytes: -1))
        #expect(!DiskPressurePolicy(isEnabled: false, minimumFreeBytes: 1_000).shouldPauseDownloads(freeBytes: 0))
        #expect(DiskPressurePolicy().minimumFreeBytes == 2 * 1_073_741_824)
    }

    @Test("Shortfall accounts for data already on disk and the reserve")
    func shortfall() {
        func check(_ required: Int64, onDisk: Int64, free: Int64, reserve: Int64) -> Int64? {
            DiskPressurePolicy.shortfall(required: required, alreadyOnDisk: onDisk, freeBytes: free, reserve: reserve)
        }
        #expect(check(10, onDisk: 4, free: 100, reserve: 50) == nil)
        #expect(check(100, onDisk: 0, free: 100, reserve: 10) == 10)
        #expect(check(100, onDisk: 0, free: 110, reserve: 10) == nil)
        #expect(check(100, onDisk: 0, free: 109, reserve: 10) == 1)
        // More on disk than required: only the reserve is needed.
        #expect(check(100, onDisk: 500, free: 5, reserve: 10) == 5)
        #expect(check(0, onDisk: 0, free: 0, reserve: 0) == nil)
        #expect(DiskPressurePolicy.shortfall(required: 100, freeBytes: 50, reserve: 0) == 50)
    }
}

@Suite("Queue ordering")
struct QueuePlannerTests {
    private let a = Sample.id("a"), b = Sample.id("b"), c = Sample.id("c"), d = Sample.id("d"), e = Sample.id("e")
    private var queue: [TorrentID] { [a, b, c, d, e] }

    private func move(_ move: QueueMove, _ selected: Set<TorrentID>) -> [TorrentID] {
        QueuePlanner.simulate(move, selected: selected, queue: queue)
    }

    @Test("Move to top keeps the selection's relative order")
    func top() {
        #expect(move(.top, [c]) == [c, a, b, d, e])
        #expect(move(.top, [b, d]) == [b, d, a, c, e])
        #expect(move(.top, [c, d]) == [c, d, a, b, e])
        #expect(move(.top, [a]) == queue)
        #expect(move(.top, [a, b]) == queue)
    }

    @Test("Move up swaps with the previous unselected item")
    func up() {
        #expect(move(.up, [c]) == [a, c, b, d, e])
        #expect(move(.up, [a]) == queue)
        #expect(move(.up, [a, b]) == queue)                 // block already at the top
        #expect(move(.up, [b, c]) == [b, c, a, d, e])       // contiguous block moves together
        #expect(move(.up, [b, d]) == [b, a, d, c, e])       // non-contiguous items move independently
        #expect(move(.up, [a, c]) == [a, c, b, d, e])       // the first can't move, the other still does
    }

    @Test("Move down swaps with the next unselected item")
    func down() {
        #expect(move(.down, [c]) == [a, b, d, c, e])
        #expect(move(.down, [e]) == queue)
        #expect(move(.down, [d, e]) == queue)
        #expect(move(.down, [b, c]) == [a, d, b, c, e])
        #expect(move(.down, [b, d]) == [a, c, b, e, d])
    }

    @Test("Move to bottom keeps the selection's relative order")
    func bottom() {
        #expect(move(.bottom, [b]) == [a, c, d, e, b])
        #expect(move(.bottom, [b, d]) == [a, c, e, b, d])
        #expect(move(.bottom, [e]) == queue)
        #expect(move(.bottom, [d, e]) == queue)
    }

    @Test("Selected torrents that aren't queued are ignored", arguments: QueueMove.allCases)
    func notQueued(direction: QueueMove) {
        let outsider = Sample.id("f")
        #expect(move(direction, [outsider]) == queue)
        #expect(move(direction, []) == queue)
        let withOutsider = move(direction, [c, outsider])
        #expect(withOutsider == move(direction, [c]))
        #expect(!withOutsider.contains(outsider))
    }

    @Test("Every move is a permutation of the queue", arguments: QueueMove.allCases)
    func permutation(direction: QueueMove) {
        for selection in [Set([a]), [c], [e], [a, e], [b, c, d], Set(queue)] {
            let result = move(direction, selection)
            #expect(result.count == queue.count)
            #expect(Set(result) == Set(queue))
        }
    }

    @Test("Application order skips torrents outside the queue")
    func applicationOrder() {
        let positions: [TorrentID: Int] = [a: 0, b: 3, c: -1, d: 1]
        #expect(QueuePlanner.applicationOrder(for: .up, positions: positions) == [a, d, b])
        #expect(QueuePlanner.applicationOrder(for: .bottom, positions: positions) == [a, d, b])
        #expect(QueuePlanner.applicationOrder(for: .down, positions: positions) == [b, d, a])
        #expect(QueuePlanner.applicationOrder(for: .top, positions: positions) == [b, d, a])
        #expect(QueuePlanner.applicationOrder(for: .top, positions: [c: -1]).isEmpty)
    }
}
