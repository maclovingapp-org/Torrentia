import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Status filters")
struct StatusFilterTests {
    private let now = Sample.date(2024, 6, 1, 12)

    /// A torrent that should match `filter`, and one that should not.
    private func examples(for filter: StatusFilter) -> (match: TorrentSnapshot, miss: TorrentSnapshot, stalled: Bool) {
        let idle = Sample.snapshot(activity: .paused) { $0.addedDate = now.addingTimeInterval(-10 * 86_400) }
        switch filter {
        case .all: return (idle, idle, false)
        case .downloading: return (Sample.snapshot(activity: .downloadingMetadata), Sample.snapshot(activity: .queued), false)
        case .seeding: return (Sample.snapshot(activity: .seeding), Sample.snapshot(activity: .finished), false)
        case .completed:
            return (Sample.snapshot(activity: .finished) { $0.wantedBytes = 10; $0.wantedDoneBytes = 10 },
                    Sample.snapshot(activity: .downloading) { $0.wantedBytes = 10; $0.wantedDoneBytes = 9 }, false)
        case .active: return (Sample.snapshot(activity: .seeding) { $0.uploadRate = 5 }, Sample.snapshot(activity: .seeding), false)
        case .paused: return (Sample.snapshot(activity: .paused), Sample.snapshot(activity: .queued), false)
        case .queued: return (Sample.snapshot(activity: .queued), Sample.snapshot(activity: .paused), false)
        case .stalled: return (idle, idle, true)
        case .checking: return (Sample.snapshot(activity: .checkingResumeData), Sample.snapshot(activity: .movingStorage), false)
        case .errors: return (Sample.snapshot(activity: .error), Sample.snapshot(activity: .downloading), false)
        case .recentlyAdded: return (Sample.snapshot { $0.addedDate = now.addingTimeInterval(-3_600) }, idle, false)
        }
    }

    @Test("Each filter matches its example and rejects the counter-example", arguments: StatusFilter.allCases)
    func matches(filter: StatusFilter) {
        let (match, miss, stalled) = examples(for: filter)
        #expect(filter.matches(match, isStalled: stalled, now: now))
        #expect(filter.matches(miss, isStalled: false, now: now) == (filter == .all))
        #expect(!filter.title.isEmpty && !filter.symbolName.isEmpty && filter.id == filter.rawValue)
    }

    @Test("Completed needs metadata and a non-empty selection")
    func completedEdgeCases() {
        let noSelection = Sample.snapshot(activity: .finished) { $0.wantedBytes = 0; $0.wantedDoneBytes = 0 }
        #expect(!StatusFilter.completed.matches(noSelection, isStalled: false, now: now))
        let noMetadata = Sample.snapshot { $0.wantedBytes = 5; $0.wantedDoneBytes = 5; $0.hasMetadata = false }
        #expect(!StatusFilter.completed.matches(noMetadata, isStalled: false, now: now))
        let partialSelectionDone = Sample.snapshot(activity: .finished) { $0.wantedBytes = 5; $0.wantedDoneBytes = 5; $0.totalBytes = 50 }
        #expect(StatusFilter.completed.matches(partialSelectionDone, isStalled: false, now: now))
    }

    @Test("An error message alone counts as an error")
    func errorMessage() {
        let t = Sample.snapshot(activity: .seeding) { $0.errorMessage = "Disk full" }
        #expect(StatusFilter.errors.matches(t, isStalled: false, now: now))
    }

    @Test("Recently added window is inclusive and configurable")
    func recentWindow() {
        let exactlyOneDay = Sample.snapshot { $0.addedDate = now.addingTimeInterval(-86_400) }
        #expect(StatusFilter.recentlyAdded.matches(exactlyOneDay, isStalled: false, now: now))
        let older = Sample.snapshot { $0.addedDate = now.addingTimeInterval(-86_401) }
        #expect(!StatusFilter.recentlyAdded.matches(older, isStalled: false, now: now))
        #expect(StatusFilter.recentlyAdded.matches(older, isStalled: false, now: now, recentWindow: 7 * 86_400))
    }
}

@Suite("Torrent search")
struct TorrentSearchTests {
    private let context: TorrentFilterContext = {
        let snapshot = Sample.snapshot(TorrentID(Sample.v1)!, name: "Ubuntu 24.04 Desktop ISO") {
            $0.infoHashes = InfoHashes(v1: Sample.v1, v2: Sample.v2)
            $0.savePath = "/Volumes/Media/Downloads"
        }
        return TorrentFilterContext(snapshot: snapshot, labels: [TorrentLabel(name: "Linux Café")],
                                    group: BandwidthGroup(name: "Night owls"),
                                    fileNames: ["README.md", "ubuntu.iso"], trackerHosts: ["tracker.example.org"])
    }()

    @Test("Empty queries match everything", arguments: ["", "   ", " \t "])
    func empty(query: String) {
        #expect(TorrentSearch(query).isEmpty)
        #expect(TorrentSearch(query).matches(context))
    }

    @Test("Plain terms search every field", arguments: [
        "ubuntu", "DESKTOP", "readme", "tracker.example", "linux", "night", "c12fe1", "5f1a2b", "volumes/media",
    ])
    func plainTerms(query: String) {
        #expect(TorrentSearch(query).matches(context))
    }

    @Test("All terms must match")
    func conjunction() {
        #expect(TorrentSearch("ubuntu iso").matches(context))
        #expect(TorrentSearch("  ubuntu   desktop  ").matches(context))
        #expect(!TorrentSearch("ubuntu fedora").matches(context))
    }

    @Test("Search ignores case and diacritics")
    func insensitive() {
        #expect(TorrentSearch("CAFE").matches(context))
        #expect(TorrentSearch("café").matches(context))
        #expect(TorrentSearch("ÜBUNTU").matches(context))
    }

    @Test("Qualifiers narrow a term to one field", arguments: [
        ("label:café", true), ("label:linux", true), ("label:ubuntu", false),
        ("tracker:example.org", true), ("tracker:ubuntu", false),
        ("hash:c12fe1c0", true), ("hash:5F1A2B", true), ("hash:ubuntu", false),
        ("file:readme", true), ("file:desktop", false),
        ("path:media", true), ("path:ubuntu", false),
        ("LABEL:Linux", true),
    ])
    func qualifiers(query: String, expected: Bool) {
        #expect(TorrentSearch(query).matches(context) == expected)
    }

    @Test("Qualified and plain terms combine")
    func mixed() {
        #expect(TorrentSearch("ubuntu label:linux tracker:example").matches(context))
        #expect(!TorrentSearch("ubuntu label:movies").matches(context))
        #expect(!TorrentSearch("label:linux fedora").matches(context))
    }

    @Test("Unknown qualifiers are searched as plain text")
    func unknownQualifier() {
        let named = TorrentFilterContext(snapshot: Sample.snapshot(name: "Talk: foo:bar special"))
        #expect(TorrentSearch("foo:bar").matches(named))
        #expect(!TorrentSearch("foo:baz").matches(named))
    }

    @Test("Torrents without the searched field don't match")
    func missingFields() {
        let bare = TorrentFilterContext(snapshot: Sample.snapshot(name: "Bare"))
        #expect(!TorrentSearch("label:x").matches(bare))
        #expect(!TorrentSearch("tracker:x").matches(bare))
        #expect(!TorrentSearch("file:x").matches(bare))
    }
}

@Suite("Smart filters")
struct SmartFilterTests {
    private let now = Sample.date(2024, 6, 1, 12)

    private var context: TorrentFilterContext {
        let snapshot = Sample.snapshot(name: "Episode 10 – Café", activity: .seeding) {
            $0.progress = 0.5
            $0.allTimeUploaded = 300; $0.allTimeDownloaded = 200
            $0.wantedBytes = 100 * 1_048_576
            $0.addedDate = now.addingTimeInterval(-2 * 86_400)
            $0.downloadRate = 2_048; $0.uploadRate = 10_240
            $0.savePath = "/Volumes/Media/TV"
            $0.isPrivate = true
        }
        return TorrentFilterContext(snapshot: snapshot,
                                    labels: [TorrentLabel(name: "Movies"), TorrentLabel(name: "TV")],
                                    trackerHosts: ["tracker.example.org", "backup.example.net"])
    }

    private func check(_ field: SmartCondition.Field, _ comparison: SmartCondition.Comparison, _ value: String,
                       in context: TorrentFilterContext? = nil) -> Bool {
        SmartCondition(field: field, comparison: comparison, value: value).matches(context ?? self.context, now: now)
    }

    @Test("Text fields support every comparison")
    func textFields() {
        #expect(check(.name, .contains, "episode"))
        #expect(check(.name, .contains, "CAFÉ"))            // case-insensitive
        #expect(!check(.name, .doesNotContain, "EPISODE"))
        #expect(check(.name, .doesNotContain, "movie"))
        #expect(check(.name, .equals, "episode 10 – cafe"))
        #expect(!check(.name, .equals, "episode"))
        #expect(check(.name, .greaterThan, "Episode 9"))    // numeric-aware ordering
        #expect(check(.name, .lessThan, "Episode 11"))
        #expect(check(.savePath, .contains, "media/tv"))
        #expect(check(.status, .equals, "seeding"))
        #expect(!check(.status, .equals, "paused"))
    }

    @Test("Label and tracker conditions use collection semantics")
    func collections() {
        #expect(check(.label, .contains, "mov"))
        #expect(check(.label, .equals, "tv"))
        #expect(!check(.label, .equals, "t"))
        #expect(!check(.label, .doesNotContain, "mov"))      // one label contains it
        #expect(check(.label, .doesNotContain, "music"))     // none contains it
        #expect(check(.tracker, .contains, "backup"))
        #expect(!check(.tracker, .doesNotContain, "example"))
        #expect(check(.tracker, .doesNotContain, "other.org"))

        let unlabelled = TorrentFilterContext(snapshot: context.snapshot)
        #expect(!check(.label, .contains, "x", in: unlabelled))
        #expect(!check(.label, .equals, "", in: unlabelled))
        #expect(check(.label, .doesNotContain, "x", in: unlabelled))
        #expect(check(.tracker, .doesNotContain, "x", in: unlabelled))
    }

    @Test("Numeric fields compare in display units", arguments: [
        (SmartCondition.Field.progress, ["49.5", "50", "50.5"]),       // percent
        (.ratio, ["1.4", "1.5", "1.6"]),
        (.size, ["99", "100", "101"]),                                 // MiB
        (.downloadSpeed, ["1", "2", "3"]),                             // KiB/s
        (.uploadSpeed, ["9", "10", "11"]),
    ])
    func numeric(field: SmartCondition.Field, values: [String]) {
        let (below, equal, above) = (values[0], values[1], values[2])
        #expect(check(field, .greaterThan, below))
        #expect(!check(field, .greaterThan, equal))
        #expect(check(field, .equals, equal))
        #expect(check(field, .lessThan, above))
        #expect(!check(field, .lessThan, equal))
        #expect(!check(field, .contains, equal))            // text comparisons don't apply to numbers
        #expect(!check(field, .doesNotContain, equal))
    }

    @Test("Numbers accept a comma decimal separator; junk never matches")
    func numericParsing() {
        #expect(check(.progress, .greaterThan, "49,5"))
        #expect(check(.ratio, .equals, "1,5"))
        #expect(!check(.progress, .greaterThan, "fifty"))
        #expect(!check(.progress, .lessThan, ""))
    }

    @Test("Added within days")
    func addedWithinDays() {
        #expect(check(.addedWithinDays, .equals, "3"))
        #expect(check(.addedWithinDays, .equals, "2"))
        #expect(!check(.addedWithinDays, .equals, "1"))
        #expect(!check(.addedWithinDays, .equals, "soon"))
    }

    @Test("Private flag", arguments: [("true", true), ("TRUE", true), ("1", true), ("false", false), ("0", false), ("yes", false)])
    func isPrivate(value: String, expected: Bool) {
        #expect(check(.isPrivate, .equals, value) == expected)
    }

    @Test("All and any conjunctions")
    func conjunctions() {
        let yes = SmartCondition(field: .name, comparison: .contains, value: "episode")
        let no = SmartCondition(field: .name, comparison: .contains, value: "zebra")
        func filter(_ conjunction: SmartFilter.Conjunction, _ conditions: [SmartCondition]) -> Bool {
            SmartFilter(name: "F", conjunction: conjunction, conditions: conditions).matches(context, now: now)
        }
        #expect(filter(.all, [yes, yes]))
        #expect(!filter(.all, [yes, no]))
        #expect(filter(.any, [no, yes]))
        #expect(!filter(.any, [no, no]))
        #expect(filter(.all, []))
        #expect(filter(.any, []))
    }

    @Test("Smart filters round-trip through Codable")
    func codable() throws {
        let filter = SmartFilter(name: "Big private", conjunction: .any, conditions: [
            SmartCondition(field: .size, comparison: .greaterThan, value: "1024"),
            SmartCondition(field: .isPrivate, comparison: .equals, value: "true"),
        ])
        #expect(try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(filter)) == filter)
    }
}

@Suite("Bandwidth groups")
struct BandwidthGroupTests {
    @Test("Zero means unlimited")
    func unlimited() {
        let result = BandwidthGroup.distribute(limit: 0, activeMembers: 3, idleMembers: 2)
        #expect(result.active == 0 && result.idle == 0)
        let negative = BandwidthGroup.distribute(limit: -10, activeMembers: 3, idleMembers: 2)
        #expect(negative.active == 0 && negative.idle == 0)
    }

    @Test("Active members split the limit evenly")
    func evenSplit() {
        let result = BandwidthGroup.distribute(limit: 100_000, activeMembers: 2, idleMembers: 0)
        #expect(result.active == 50_000)
        #expect(result.idle == 0)
    }

    @Test("Idle members get a small reserved floor")
    func idleFloor() {
        let result = BandwidthGroup.distribute(limit: 100_000, activeMembers: 2, idleMembers: 3)
        #expect(result.idle == 2_000)
        #expect(result.active == 47_000)
        #expect(result.active * 2 + result.idle * 3 == 100_000)
    }

    @Test("The idle reserve is capped at a quarter of the limit")
    func reserveCap() {
        let result = BandwidthGroup.distribute(limit: 100_000, activeMembers: 1, idleMembers: 100)
        #expect(result.active == 75_000)
        #expect(result.idle == 1_024)                      // per-member minimum
    }

    @Test("Only idle members")
    func onlyIdle() {
        let result = BandwidthGroup.distribute(limit: 100_000, activeMembers: 0, idleMembers: 2)
        #expect(result.active == 0)
        #expect(result.idle == 2_000)
    }

    @Test("Tiny limits still give everyone at least 1 KiB/s")
    func tinyLimits() {
        let result = BandwidthGroup.distribute(limit: 2_000, activeMembers: 4, idleMembers: 1)
        #expect(result.active == 1_024)
        #expect(result.idle == 1_024)
    }
}

@Suite("Torrent sorting")
struct TorrentSorterTests {
    /// Two torrents where `low` sorts before `high` for `key`. Names are chosen so the
    /// name tie-breaker would order them the other way round.
    private func pair(for key: TorrentSortKey) -> (low: TorrentSnapshot, high: TorrentSnapshot) {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        func make(_ id: Character, _ name: String, _ configure: (inout TorrentSnapshot) -> Void) -> TorrentSnapshot {
            Sample.snapshot(Sample.id(id), name: name, activity: .seeding, configure: configure)
        }
        switch key {
        case .name: return (make("a", "Alpha", { _ in }), make("b", "Zed", { _ in }))
        case .status:
            return (make("a", "Zed", { $0.activity = .error }), make("b", "Alpha", { $0.activity = .paused }))
        case .progress: return (make("a", "Zed", { $0.progress = 0.1 }), make("b", "Alpha", { $0.progress = 0.9 }))
        case .size: return (make("a", "Zed", { $0.wantedBytes = 1 }), make("b", "Alpha", { $0.wantedBytes = 2 }))
        case .eta:
            func downloading(_ rate: Int64) -> (inout TorrentSnapshot) -> Void {
                { $0.activity = .downloading; $0.wantedBytes = 1_000; $0.downloadRate = rate }
            }
            return (make("a", "Zed", downloading(100)), make("b", "Alpha", downloading(10)))
        case .ratio:
            return (make("a", "Zed", { $0.allTimeDownloaded = 10; $0.allTimeUploaded = 1 }),
                    make("b", "Alpha", { $0.allTimeDownloaded = 10; $0.allTimeUploaded = 2 }))
        case .addedDate:
            return (make("a", "Zed", { $0.addedDate = base }), make("b", "Alpha", { $0.addedDate = base.addingTimeInterval(1) }))
        case .activity:
            return (make("a", "Zed", { $0.lastUploadDate = base }), make("b", "Alpha", { $0.lastDownloadDate = base.addingTimeInterval(60) }))
        case .downloadSpeed: return (make("a", "Zed", { $0.downloadRate = 1 }), make("b", "Alpha", { $0.downloadRate = 2 }))
        case .uploadSpeed: return (make("a", "Zed", { $0.uploadRate = 1 }), make("b", "Alpha", { $0.uploadRate = 2 }))
        case .queue: return (make("a", "Zed", { $0.queuePosition = 0 }), make("b", "Alpha", { $0.queuePosition = 1 }))
        case .tracker:
            return (make("a", "Zed", { $0.currentTracker = "https://a.example/announce" }),
                    make("b", "Alpha", { $0.currentTracker = "https://b.example/announce" }))
        }
    }

    @Test("Every key sorts ascending and descending", arguments: TorrentSortKey.allCases)
    func eachKey(key: TorrentSortKey) {
        let (low, high) = pair(for: key)
        #expect(TorrentSorter.sort([high, low], by: TorrentSortDescriptor(key: key, ascending: true)).map(\.id) == [low.id, high.id])
        #expect(TorrentSorter.sort([low, high], by: TorrentSortDescriptor(key: key, ascending: false)).map(\.id) == [high.id, low.id])
        #expect(!key.title.isEmpty && key.id == key.rawValue)
    }

    @Test("Ties fall back to name, then id, in both directions")
    func ties() {
        let items = [
            Sample.snapshot(Sample.id("2"), name: "b"),
            Sample.snapshot(Sample.id("3"), name: "a"),
            Sample.snapshot(Sample.id("1"), name: "a"),
            Sample.snapshot(Sample.id("4"), name: "item 10"),
            Sample.snapshot(Sample.id("5"), name: "item 9"),
        ]
        // Names compare like Finder ("item 9" before "item 10"); equal names fall back to id.
        let expected = [Sample.id("1"), Sample.id("3"), Sample.id("2"), Sample.id("5"), Sample.id("4")]
        for ascending in [true, false] {
            let sorted = TorrentSorter.sort(items, by: TorrentSortDescriptor(key: .progress, ascending: ascending))
            #expect(sorted.map(\.id) == expected)
            // Deterministic regardless of input order.
            #expect(TorrentSorter.sort(items.reversed(), by: TorrentSortDescriptor(key: .progress, ascending: ascending)).map(\.id) == expected)
        }
    }

    @Test("Unknown ETAs sort last when ascending")
    func etaNilLast() {
        let known = Sample.snapshot(Sample.id("a"), name: "Z", activity: .downloading) { $0.wantedBytes = 100; $0.downloadRate = 1 }
        let unknown = Sample.snapshot(Sample.id("b"), name: "A", activity: .paused)
        #expect(TorrentSorter.sort([unknown, known], by: TorrentSortDescriptor(key: .eta, ascending: true)).map(\.id) == [known.id, unknown.id])
    }

    @Test("Torrents outside the queue sort after queued ones")
    func queueOutsidersLast() {
        let seeding = Sample.snapshot(Sample.id("a"), name: "A") { $0.queuePosition = -1 }
        let queued = Sample.snapshot(Sample.id("b"), name: "B") { $0.queuePosition = 7 }
        #expect(TorrentSorter.sort([seeding, queued], by: .default).map(\.id) == [queued.id, seeding.id])
        #expect(TorrentSortDescriptor.default == TorrentSortDescriptor(key: .queue, ascending: true))
    }

    @Test("Infinite ratios sort as the largest; missing trackers sort last")
    func extremes() {
        let infinite = Sample.snapshot(Sample.id("a"), name: "A") { $0.allTimeUploaded = 5 }
        let big = Sample.snapshot(Sample.id("b"), name: "B") { $0.allTimeDownloaded = 1; $0.allTimeUploaded = 1_000_000 }
        #expect(TorrentSorter.sort([infinite, big], by: TorrentSortDescriptor(key: .ratio, ascending: true)).map(\.id) == [big.id, infinite.id])

        let none = Sample.snapshot(Sample.id("c"), name: "A")
        let tracked = Sample.snapshot(Sample.id("d"), name: "B") { $0.currentTracker = "udp://zzz.example:80" }
        #expect(TorrentSorter.sort([none, tracked], by: TorrentSortDescriptor(key: .tracker, ascending: true)).map(\.id) == [tracked.id, none.id])
    }

    @Test("Status ranks: errors first, both checking states share a rank, paused last")
    func statusRanks() {
        func rank(_ activity: TorrentActivity) -> Int { TorrentSorter.statusRank(Sample.snapshot(activity: activity)) }
        let ranks = TorrentActivity.allCases.map(rank)
        #expect(Set(ranks).count == TorrentActivity.allCases.count - 1)
        #expect(rank(.checkingFiles) == rank(.checkingResumeData))
        #expect(rank(.error) == ranks.min())
        #expect(rank(.paused) == ranks.max())
        #expect(rank(.downloading) < rank(.queued) && rank(.queued) < rank(.seeding))
    }

    @Test("Volatile keys are the ones that change every refresh")
    func volatileKeys() {
        let volatile = Set(TorrentSortKey.allCases.filter(\.isVolatile))
        #expect(volatile == [.progress, .eta, .ratio, .activity, .downloadSpeed, .uploadSpeed, .status])
    }
}
