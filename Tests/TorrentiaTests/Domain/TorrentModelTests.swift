import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Torrent identity and info hashes")
struct TorrentIDTests {
    @Test("40- and 64-digit hex ids are valid and normalised to lowercase")
    func validIDs() throws {
        let v1 = try #require(TorrentID(Sample.v1.uppercased()))
        #expect(v1.rawValue == Sample.v1)
        let v2 = try #require(TorrentID(Sample.v2))
        #expect(v2.rawValue == Sample.v2)
        #expect(TorrentID("AbCdEf" + String(repeating: "0", count: 34))?.rawValue == "abcdef" + String(repeating: "0", count: 34))
    }

    @Test("Invalid ids are rejected", arguments: [
        "", String(repeating: "a", count: 39), String(repeating: "a", count: 41),
        String(repeating: "a", count: 63), String(repeating: "a", count: 65),
        String(repeating: "g", count: 40), String(repeating: "a", count: 39) + " ",
        String(repeating: "a", count: 38) + "é", "0x" + String(repeating: "a", count: 38),
    ])
    func invalidIDs(text: String) {
        #expect(TorrentID(text) == nil)
    }

    @Test("init(v1:v2:) prefers v1, falls back to v2, and rejects zero hashes")
    func pairInitializer() {
        let zero40 = String(repeating: "0", count: 40), zero64 = String(repeating: "0", count: 64)
        #expect(TorrentID(v1: Sample.v1, v2: Sample.v2)?.rawValue == Sample.v1)
        #expect(TorrentID(v1: nil, v2: Sample.v2)?.rawValue == Sample.v2)
        #expect(TorrentID(v1: zero40, v2: Sample.v2)?.rawValue == Sample.v2)
        #expect(TorrentID(v1: zero40, v2: zero64) == nil)
        #expect(TorrentID(v1: nil, v2: nil) == nil)
        // A 64-digit value in the v1 slot (or 40 in v2) is not accepted.
        #expect(TorrentID(v1: Sample.v2, v2: nil) == nil)
        #expect(TorrentID(v1: nil, v2: Sample.v1) == nil)
        #expect(TorrentID(v1: "nothex", v2: Sample.v2)?.rawValue == Sample.v2)
    }

    @Test("Short form, description, ordering and Codable")
    func conveniences() throws {
        let id = Sample.id("b")
        #expect(id.short == "bbbbbbbb")
        #expect(id.description == id.rawValue)
        #expect(Sample.id("a") < Sample.id("b"))
        #expect([Sample.id("c"), Sample.id("a"), Sample.id("b")].sorted() == [Sample.id("a"), Sample.id("b"), Sample.id("c")])

        let data = try JSONEncoder().encode([id])
        #expect(String(decoding: data, as: UTF8.self) == "[\"\(id.rawValue)\"]")
        #expect(try JSONDecoder().decode([TorrentID].self, from: data) == [id])
        let upper = Data("[\"\(id.rawValue.uppercased())\"]".utf8)
        #expect(try JSONDecoder().decode([TorrentID].self, from: upper) == [id])
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([TorrentID].self, from: Data(#"["nope"]"#.utf8)) }
    }

    @Test("InfoHashes drop zero and empty hashes and lowercase the rest")
    func infoHashesNormalisation() {
        let hashes = InfoHashes(v1: Sample.v1.uppercased(), v2: "")
        #expect(hashes.v1 == Sample.v1)
        #expect(hashes.v2 == nil)
        #expect(InfoHashes(v1: String(repeating: "0", count: 40), v2: nil).v1 == nil)
        #expect(InfoHashes(v1: nil, v2: String(repeating: "0", count: 64)).v2 == nil)
        #expect(InfoHashes(v1: nil, v2: nil).id == nil)
    }

    @Test("Protocol version reflects which hashes are present")
    func protocolVersion() {
        #expect(InfoHashes(v1: Sample.v1, v2: Sample.v2).protocolVersion == .hybrid)
        #expect(InfoHashes(v1: Sample.v1, v2: nil).protocolVersion == .v1)
        #expect(InfoHashes(v1: nil, v2: Sample.v2).protocolVersion == .v2)
        #expect(InfoHashes(v1: nil, v2: nil).protocolVersion == .unknown)
        for version in ProtocolVersion.allCases { #expect(!version.displayName.isEmpty) }
    }

    @Test("overlaps() matches on either hash")
    func overlaps() {
        let hybrid = InfoHashes(v1: Sample.v1, v2: Sample.v2)
        #expect(hybrid.overlaps(InfoHashes(v1: Sample.v1, v2: nil)))
        #expect(hybrid.overlaps(InfoHashes(v1: nil, v2: Sample.v2)))
        #expect(InfoHashes(v1: nil, v2: Sample.v2).overlaps(hybrid))
        #expect(!hybrid.overlaps(InfoHashes(v1: Sample.hex40("d"), v2: Sample.hex64("e"))))
        #expect(!InfoHashes(v1: Sample.v1, v2: nil).overlaps(InfoHashes(v1: nil, v2: Sample.v2)))
        #expect(!InfoHashes(v1: nil, v2: nil).overlaps(InfoHashes(v1: nil, v2: nil)))
    }
}

@Suite("Torrent snapshot derived values")
struct TorrentSnapshotTests {
    @Test("Ratio uses the larger of downloaded and completed bytes")
    func ratio() {
        #expect(Sample.snapshot { $0.allTimeUploaded = 150; $0.allTimeDownloaded = 100 }.ratio == 1.5)
        // Seeded from disk: nothing downloaded, but 100 bytes complete.
        #expect(Sample.snapshot { $0.allTimeUploaded = 50; $0.wantedDoneBytes = 100 }.ratio == 0.5)
        #expect(Sample.snapshot { $0.allTimeUploaded = 10 }.ratio == .infinity)
        #expect(Sample.snapshot().ratio == 0)
    }

    @Test("ETA only while downloading with a rate and data left")
    func eta() {
        let base = Sample.snapshot(activity: .downloading) {
            $0.wantedBytes = 1_000; $0.wantedDoneBytes = 0; $0.downloadRate = 100
        }
        #expect(base.eta == 10)
        var metadata = base; metadata.activity = .downloadingMetadata
        #expect(metadata.eta == 10)
        var paused = base; paused.activity = .paused
        #expect(paused.eta == nil)
        var idle = base; idle.downloadRate = 0
        #expect(idle.eta == nil)
        var done = base; done.wantedDoneBytes = 1_000
        #expect(done.eta == nil)
    }

    @Test("Remaining bytes never go negative")
    func remaining() {
        #expect(Sample.snapshot { $0.wantedBytes = 10; $0.wantedDoneBytes = 4 }.remainingBytes == 6)
        #expect(Sample.snapshot { $0.wantedBytes = 10; $0.wantedDoneBytes = 40 }.remainingBytes == 0)
    }

    @Test("isActive covers transfer, checking and metadata states", arguments: TorrentActivity.allCases)
    func isActive(activity: TorrentActivity) {
        let idle = Sample.snapshot(activity: activity)
        let expected = activity.isChecking || activity == .downloadingMetadata
        #expect(idle.isActive == expected)
        #expect(Sample.snapshot(activity: activity) { $0.downloadRate = 1 }.isActive)
        #expect(Sample.snapshot(activity: activity) { $0.uploadRate = 1 }.isActive)
    }

    @Test("Activity classification helpers")
    func activityHelpers() {
        #expect(TorrentActivity.checkingFiles.isChecking && TorrentActivity.checkingResumeData.isChecking)
        #expect(TorrentActivity.downloading.isDownloadingLike && TorrentActivity.downloadingMetadata.isDownloadingLike)
        #expect(TorrentActivity.finished.isComplete && TorrentActivity.seeding.isComplete)
        #expect(!TorrentActivity.paused.isComplete && !TorrentActivity.queued.isDownloadingLike)
    }

    @Test("Force-started means not auto-managed and not paused")
    func forceStarted() {
        #expect(Sample.snapshot { $0.isAutoManaged = false; $0.isPaused = false }.isForceStarted)
        #expect(!Sample.snapshot { $0.isAutoManaged = false; $0.isPaused = true }.isForceStarted)
        #expect(!Sample.snapshot { $0.isAutoManaged = true }.isForceStarted)
    }

    @Test("Tracker host, wasted bytes and protocol version")
    func misc() {
        let s = Sample.snapshot {
            $0.currentTracker = "https://tracker.example.org:8443/announce?passkey=x"
            $0.failedBytes = 3; $0.redundantBytes = 4
        }
        #expect(s.trackerHost == "tracker.example.org")
        #expect(s.wastedBytes == 7)
        #expect(s.protocolVersion == .v1)
        #expect(Sample.snapshot().trackerHost == nil)
    }
}

@Suite("File priorities")
struct FilePriorityTests {
    @Test("Raw values match libtorrent's download priorities")
    func rawValues() {
        #expect(FilePriority.skip.rawValue == 0)
        #expect(FilePriority.low.rawValue == 1)
        #expect(FilePriority.normal.rawValue == 4)
        #expect(FilePriority.high.rawValue == 7)
    }

    @Test("Engine values map onto the four levels", arguments: [
        (-5, FilePriority.skip), (-1, .skip), (0, .skip), (1, .low), (2, .low), (3, .low),
        (4, .normal), (5, .normal), (6, .high), (7, .high), (8, .high), (255, .high), (Int.max, .high), (Int.min, .skip),
    ])
    func engineMapping(value: Int, expected: FilePriority) {
        #expect(FilePriority(engineValue: value) == expected)
    }

    @Test("Mapping a level's own raw value is the identity", arguments: FilePriority.allCases)
    func identity(priority: FilePriority) {
        #expect(FilePriority(engineValue: priority.rawValue) == priority)
        #expect(priority.id == priority.rawValue)
        #expect(!priority.displayName.isEmpty && !priority.symbolName.isEmpty)
    }

    @Test("Only skip is unwanted; levels are ordered")
    func wantedAndOrder() {
        #expect(!FilePriority.skip.isWanted)
        #expect(FilePriority.low.isWanted && FilePriority.normal.isWanted && FilePriority.high.isWanted)
        #expect(FilePriority.skip < .low && FilePriority.low < .normal && FilePriority.normal < .high)
        #expect([FilePriority.high, .skip, .normal, .low].sorted() == [.skip, .low, .normal, .high])
        #expect([FilePriority.low, .high, .normal].max() == .high)
    }

    @Test("File status progress and completeness")
    func fileStatus() {
        let half = FileStatus(index: 0, path: "dir/a.bin", size: 100, downloaded: 50, priority: .normal)
        #expect(half.progress == 0.5)
        #expect(!half.isComplete)
        #expect(half.name == "a.bin")
        #expect(FileStatus(index: 1, path: "e", size: 0, downloaded: 0, priority: .skip).progress == 1)
        #expect(FileStatus(index: 2, path: "o", size: 10, downloaded: 20, priority: .high).progress == 1)
    }

    @Test("Metadata hides pad files; file info derives name and extension")
    func metadata() {
        let files = [
            Sample.file("Show/Episode.MKV", index: 0),
            Sample.file(".pad/1", index: 1, attributes: .padFile),
        ]
        let meta = TorrentMetadata(name: "Show", infoHashes: InfoHashes(v1: Sample.v1, v2: nil), files: files,
                                   totalSize: 2, pieceLength: 16_384, numPieces: 1)
        #expect(meta.visibleFiles.map(\.index) == [0])
        #expect(files[0].name == "Episode.MKV")
        #expect(files[0].fileExtension == "mkv")
        #expect(meta.protocolVersion == .v1)
    }
}
