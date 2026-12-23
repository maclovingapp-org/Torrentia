import CryptoKit
import Foundation
import Testing
@testable import TorrentiaDomain

private func file(_ index: Int, _ path: String, size: Int64 = 100, done: Int64 = 0, priority: FilePriority = .normal,
                  pad: Bool = false) -> FileStatus {
    FileStatus(index: index, path: path, size: size, downloaded: done, priority: priority, attributes: pad ? [.padFile] : [])
}

@Suite("“.part” suffix")
struct PartSuffixTests {
    @Test("Adding and removing are idempotent")
    func roundTrip() {
        #expect(PartSuffix.adding(to: "a.mkv") == "a.mkv.part")
        #expect(PartSuffix.adding(to: "a.mkv.part") == "a.mkv.part")
        #expect(PartSuffix.removing(from: "a.mkv.part") == "a.mkv")
        #expect(PartSuffix.removing(from: "a.mkv") == "a.mkv")
        #expect(!PartSuffix.has(".part"))
    }

    @Test("Only unfinished, real, unmarked files are marked")
    func marking() {
        let files = [file(0, "T/a.mkv"), file(1, "T/b.mkv", done: 100), file(2, "T/c.mkv", size: 0),
                     file(3, "T/.pad/1", pad: true), file(4, "T/d.mkv.part")]
        let renames = PartSuffix.renamesToMark(files)
        #expect(renames.map(\.index) == [0])
        #expect(renames.first?.path == "T/a.mkv.part")
    }

    @Test("Finished files lose the suffix; turning the feature off clears all of them")
    func unmarking() {
        let files = [file(0, "T/a.mkv.part", done: 100), file(1, "T/b.mkv.part", done: 10), file(2, "T/c.mkv", done: 100)]
        #expect(PartSuffix.renamesToUnmark(files, includingUnfinished: false).map(\.path) == ["T/a.mkv"])
        #expect(PartSuffix.renamesToUnmark(files, includingUnfinished: true).map(\.path) == ["T/a.mkv", "T/b.mkv"])
    }
}

@Suite("Renaming a torrent")
struct TorrentRenamerTests {
    @Test("A folder torrent renames every file under its top folder")
    func folder() throws {
        let plan = try #require(TorrentRenamer.plan(files: [file(0, "Old/a.mkv"), file(1, "Old/sub/b.srt.part")], newName: "New"))
        #expect(plan.topName == "New")
        #expect(plan.renames == [0: "New/a.mkv", 1: "New/sub/b.srt.part"])
    }

    @Test("A single file keeps its extension and its .part suffix")
    func singleFile() throws {
        let plan = try #require(TorrentRenamer.plan(files: [file(0, "movie.mkv.part")], newName: "Film"))
        #expect(plan.topName == "Film.mkv")
        #expect(plan.renames == [0: "Film.mkv.part"])
        let explicit = try #require(TorrentRenamer.plan(files: [file(0, "movie.mkv")], newName: "Film.MKV"))
        #expect(explicit.topName == "Film.MKV")
    }

    @Test("Unusable or unchanged names are refused")
    func refusals() {
        let files = [file(0, "Old/a.mkv")]
        #expect(TorrentRenamer.plan(files: files, newName: "") == nil)
        #expect(TorrentRenamer.plan(files: files, newName: "  ") == nil)
        #expect(TorrentRenamer.plan(files: files, newName: "a/b") == nil)
        #expect(TorrentRenamer.plan(files: files, newName: "..") == nil)
        #expect(TorrentRenamer.plan(files: files, newName: "Old") == nil)
        #expect(TorrentRenamer.plan(files: [], newName: "X") == nil)
    }
}

@Suite("Web seed lists")
struct WebSeedListTests {
    @Test("Parsing trims, drops blanks and duplicates; only http(s) with a host is valid")
    func parse() {
        #expect(WebSeedList.parse(" https://a/x \n\nhttps://a/x\nhttp://b/") == ["https://a/x", "http://b/"])
        #expect(WebSeedList.isValid("https://mirror.example.org/files/"))
        #expect(!WebSeedList.isValid("ftp://mirror.example.org/"))
        #expect(!WebSeedList.isValid("https://"))
    }

    @Test("The diff lists additions and removals in order")
    func diff() {
        let d = WebSeedList.diff(old: ["a", "b"], new: ["b", "c"])
        #expect(d.added == ["c"])
        #expect(d.removed == ["a"])
    }
}

@Suite("Limit balancer")
struct LimitBalancerTests {
    private let a = TorrentID(String(repeating: "1", count: 40))!
    private let b = TorrentID(String(repeating: "2", count: 40))!
    private let c = TorrentID(String(repeating: "3", count: 40))!

    @Test("Without priorities the engine keeps the global limit and user limits pass through")
    func passThrough() {
        let r = LimitBalancer.compute(members: [.init(id: a, userDown: 50_000), .init(id: b)], groups: [],
                                      globalDown: 1_000_000, globalUp: 0)
        #expect(!r.managesGlobalDown && !r.managesGlobalUp)
        #expect(r.limits[a]?.down == 50_000)
        #expect(r.limits[b]?.down == 0)
    }

    @Test("High priority gets a bigger share of a global limit than low")
    func priorityShares() throws {
        let r = LimitBalancer.compute(members: [.init(id: a, priority: .high), .init(id: b, priority: .low)], groups: [],
                                      globalDown: 1_000_000, globalUp: 0)
        #expect(r.managesGlobalDown)
        #expect(!r.managesGlobalUp)
        let high = try #require(r.limits[a]?.down), low = try #require(r.limits[b]?.down)
        #expect(high > low * 3)
        #expect(high + low <= 1_000_000)
    }

    @Test("A torrent that ignores global limits keeps only its own")
    func ignoresGlobal() {
        let r = LimitBalancer.compute(members: [.init(id: a, ignoresGlobal: true, userDown: 0), .init(id: b)], groups: [],
                                      globalDown: 500_000, globalUp: 0)
        #expect(r.managesGlobalDown)
        #expect(r.limits[a]?.down == 0)
        #expect((r.limits[b]?.down ?? 0) > 0 && (r.limits[b]?.down ?? 0) <= 500_000)
    }

    @Test("Group shares and the user's own limit combine as the tightest")
    func groupAndUser() {
        let group = BandwidthGroup(name: "G", downloadLimit: 200_000)
        let r = LimitBalancer.compute(members: [.init(id: a, groupID: group.id, userDown: 50_000), .init(id: b, groupID: group.id)],
                                      groups: [group], globalDown: 0, globalUp: 0)
        #expect(r.limits[a]?.down == 50_000)
        #expect((r.limits[b]?.down ?? 0) > 0 && (r.limits[b]?.down ?? 0) <= 200_000)
    }

    @Test("A torrent using little of its share leaves the rest to others")
    func redistributes() throws {
        let r = LimitBalancer.compute(members: [.init(id: a, priority: .high, downRate: 10_000), .init(id: b, priority: .low, downRate: 400_000),
                                                .init(id: c, priority: .normal, downRate: 300_000)],
                                      groups: [], globalDown: 1_000_000, globalUp: 0)
        let capped = try #require(r.limits[a]?.down)
        #expect(capped < 100_000)
        #expect((r.limits[b]?.down ?? 0) + (r.limits[c]?.down ?? 0) > 800_000)
    }

    @Test("Idle torrents keep a small floor")
    func idleFloor() {
        let r = LimitBalancer.compute(members: [.init(id: a, priority: .high), .init(id: b, isActive: false)], groups: [],
                                      globalDown: 1_000_000, globalUp: 0)
        #expect((r.limits[b]?.down ?? 0) >= 1024)
        #expect((r.limits[b]?.down ?? 0) < 100_000)
    }
}

@Suite("Automatic labels")
struct AutoLabelRuleTests {
    private let video = UUID(), linux = UUID(), other = UUID()
    private let subject = AutoLabelRule.Subject(name: "Ubuntu 26.04 Desktop", trackers: ["https://torrent.ubuntu.com/announce"],
                                                files: ["Ubuntu/ubuntu.iso", "Ubuntu/notes.TXT"])

    @Test("Each field and match kind")
    func matching() {
        #expect(AutoLabelRule(labelID: linux, field: .name, match: .contains, value: "ubuntu").matches(subject))
        #expect(AutoLabelRule(labelID: linux, field: .name, match: .beginsWith, value: "UBUNTU").matches(subject))
        #expect(AutoLabelRule(labelID: linux, field: .tracker, match: .endsWith, value: "ubuntu.com").matches(subject))
        #expect(AutoLabelRule(labelID: linux, field: .anyFile, match: .equals, value: "notes.txt").matches(subject))
        #expect(AutoLabelRule(labelID: linux, field: .fileExtension, value: ".iso").matches(subject))
        #expect(AutoLabelRule(labelID: linux, field: .name, match: .regex, value: #"\d{2}\.\d{2}"#).matches(subject))
        #expect(!AutoLabelRule(labelID: linux, field: .fileExtension, value: "mkv").matches(subject))
        #expect(!AutoLabelRule(labelID: linux, field: .name, match: .regex, value: "([").matches(subject))
        #expect(!AutoLabelRule(labelID: linux, value: "").matches(subject))
    }

    @Test("The first enabled rule with a known label wins")
    func order() {
        let rules = [AutoLabelRule(isEnabled: false, labelID: video, value: "Ubuntu"),
                     AutoLabelRule(labelID: other, value: "Ubuntu"),
                     AutoLabelRule(labelID: linux, value: "Ubuntu")]
        #expect(AutoLabelRule.label(for: subject, rules: rules, knownLabels: [video, linux]) == linux)
        #expect(AutoLabelRule.label(for: subject, rules: [], knownLabels: [linux]) == nil)
    }
}

@Suite("Reading .torrent files for Quick Look")
struct TorrentFileSummaryTests {
    private func bencode(_ v: Any) -> Data {
        switch v {
        case let i as Int: return Data("i\(i)e".utf8)
        case let s as String: return Data("\(s.utf8.count):".utf8) + Data(s.utf8)
        case let d as Data: return Data("\(d.count):".utf8) + d
        // Dictionaries are written as [(key, value)] in key order; checked before plain lists,
        // which every array also matches.
        case let m as [(String, Any)]: return Data("d".utf8) + m.map { bencode($0.0) + bencode($0.1) }.reduce(Data(), +) + Data("e".utf8)
        case let a as [Any]: return Data("l".utf8) + a.map(bencode).reduce(Data(), +) + Data("e".utf8)
        default: return Data()
        }
    }

    @Test("A multi-file torrent: files, trackers, web seeds, private flag and info hash")
    func multiFile() throws {
        let info: [(String, Any)] = [
            ("files", [[("length", 1000), ("path", ["a", "one.mkv"])] as [(String, Any)],
                       [("attr", "p"), ("length", 24), ("path", [".pad", "24"])] as [(String, Any)],
                       [("length", 20), ("path", ["two.srt"])] as [(String, Any)]]),
            ("name", "Show"), ("piece length", 16384), ("pieces", Data(repeating: 7, count: 20)), ("private", 1),
        ]
        let infoBytes = bencode(info)
        let data = bencode([("announce", "https://t.example/a"), ("announce-list", [["https://t.example/a"], ["udp://u.example:80"]]),
                            ("comment", "hello"), ("created by", "Tests"), ("creation date", 1_700_000_000), ("info", info),
                            ("url-list", "https://mirror.example/")] as [(String, Any)])
        let s = try TorrentFileSummary.parse(data)
        #expect(s.name == "Show")
        #expect(s.files.map(\.path) == ["Show/a/one.mkv", "Show/two.srt"])
        #expect(s.totalSize == 1020)
        #expect(s.trackers == ["https://t.example/a", "udp://u.example:80"])
        #expect(s.webSeeds == ["https://mirror.example/"])
        #expect(s.isPrivate)
        #expect(s.version == "v1")
        #expect(s.comment == "hello" && s.createdBy == "Tests")
        #expect(s.infoHashV1 == Insecure.SHA1.hash(data: infoBytes).map { String(format: "%02x", $0) }.joined())
    }

    @Test("A v2-only torrent reads its file tree")
    func v2() throws {
        let leaf: [(String, Any)] = [("", [("length", 42), ("pieces root", Data(repeating: 1, count: 32))] as [(String, Any)])]
        let info: [(String, Any)] = [("file tree", [("doc.pdf", leaf)] as [(String, Any)]), ("meta version", 2), ("name", "Docs"),
                                     ("piece length", 16384)]
        let s = try TorrentFileSummary.parse(bencode([("info", info)] as [(String, Any)]))
        #expect(s.version == "v2")
        #expect(s.files == [.init(path: "Docs/doc.pdf", size: 42)])
        #expect(s.infoHashV1 == nil)
    }

    @Test("Garbage and truncated data are rejected, not crashed on")
    func malformed() {
        #expect(throws: TorrentFileSummary.ParseError.self) { try TorrentFileSummary.parse(Data("not a torrent".utf8)) }
        #expect(throws: TorrentFileSummary.ParseError.self) { try TorrentFileSummary.parse(Data("d4:infod4:name3:abc".utf8)) }
        #expect(throws: TorrentFileSummary.ParseError.self) { try TorrentFileSummary.parse(Data("d4:info99999999999:x".utf8)) }
        let deep = String(repeating: "l", count: 500) + String(repeating: "e", count: 500)
        #expect(throws: TorrentFileSummary.ParseError.self) { try TorrentFileSummary.parse(Data(deep.utf8)) }
    }
}

@Suite("Automation timing")
struct AutomationTimingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("The blocklist is due after its interval, and never when off")
    func blocklist() {
        #expect(BlocklistSchedule.isDue(lastUpdated: nil, everyDays: 7, now: now))
        #expect(!BlocklistSchedule.isDue(lastUpdated: now.addingTimeInterval(-86_400), everyDays: 7, now: now))
        #expect(BlocklistSchedule.isDue(lastUpdated: now.addingTimeInterval(-8 * 86_400), everyDays: 7, now: now))
        #expect(!BlocklistSchedule.isDue(lastUpdated: nil, everyDays: 0, now: now))
        #expect(BlocklistSchedule.secondsUntilDue(lastUpdated: now.addingTimeInterval(-86_400), everyDays: 7, now: now) == 6 * 3600)
        #expect(BlocklistSchedule.secondsUntilDue(lastUpdated: now.addingTimeInterval(-7 * 86_400 + 10), everyDays: 7, now: now) == 60)
    }

    @Test("Session counter deltas, including an engine restart")
    func deltas() {
        #expect(StatisticsMath.delta(previous: nil, current: (500, 10)) == (0, 0))
        #expect(StatisticsMath.delta(previous: (100, 10), current: (500, 15)) == (400, 5))
        #expect(StatisticsMath.delta(previous: (900, 50), current: (30, 2)) == (30, 2))
    }

    @Test("Schedule notifications describe real changes only")
    func scheduleText() {
        #expect(ScheduleChangeText.describe(from: nil, to: .normal) == nil)
        #expect(ScheduleChangeText.describe(from: .normal, to: .alternativeSpeeds)?.title.contains("Alternative") == true)
        #expect(ScheduleChangeText.describe(from: .paused, to: nil) != nil)
    }
}

@Suite("Settings from older versions still load")
struct ParityCompatibilityTests {
    @Test("Torrent metadata saved before 2.5 decodes, with the new fields empty")
    func legacyMetadata() throws {
        let json = #"{"labelIDs":[],"notes":"","completionHandled":true}"#
        let meta = try JSONDecoder().decode(TorrentUserMetadata.self, from: Data(json.utf8))
        #expect(meta.completionHandled)
        #expect(meta.displayName == nil && meta.finalSavePath == nil && meta.bandwidthPriority == nil && meta.downloadLimit == nil)
    }

    @Test("An engine configuration saved before 2.5 decodes without the announce address")
    func legacyEngine() throws {
        var dict = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(EngineConfiguration())) as? [String: Any])
        dict.removeValue(forKey: "announceIP")
        dict["downloadLimit"] = 12_345
        let c = try JSONDecoder().decode(EngineConfiguration.self, from: JSONSerialization.data(withJSONObject: dict))
        #expect(c.downloadLimit == 12_345)
        #expect(c.announceIP == nil)
    }

    @Test("Only real IP addresses are announced")
    func announceValidation() {
        var c = EngineConfiguration()
        c.announceIP = "203.0.113.7"
        #expect(c.validationProblems().isEmpty)
        c.announceIP = "2001:db8::1"
        #expect(c.validationProblems().isEmpty)
        c.announceIP = "example.com"
        #expect(!c.validationProblems().isEmpty)
    }
}
