import Foundation
import Testing
@testable import TorrentiaEngine
import TorrentiaDomain
import TorrentiaPersistence

/// Lifetime and concurrency: start/stop races, removal during updates, duplicates,
/// cancellation, and shutdown while resume data is being written.
@Suite("Engine lifecycle", .serialized)
struct EngineLifecycleTests {

    static func sampleTorrent(_ name: String, size: Int = 300_000, tracker: String? = nil) async throws -> (TorrentCreationResult, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lifecycle-\(UUID().uuidString.prefix(6))")
        let content = try Fixtures.makeContent(in: dir, name: name, files: [("x.bin", size)], seed: 77)
        return (try await Fixtures.makeTorrent(source: content, tracker: tracker, version: .hybrid), dir)
    }

    @Test("Rapid start/stop cycles never crash or leak a running session")
    func startStopRaces() async throws {
        let harness = EngineHarness(name: "startstop")
        defer { harness.cleanUp() }
        for _ in 0..<5 {
            _ = try await harness.engine.start(listenPort: 0)
            await harness.engine.refresh()
            await harness.engine.stop(timeout: 1)
            #expect(await harness.engine.isRunning == false)
        }
        // Stop without start and double stop are harmless.
        await harness.engine.stop(timeout: 1)
        await harness.engine.stop(timeout: 1)
        // Concurrent refresh + stop.
        _ = try await harness.engine.start(listenPort: 0)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 { group.addTask { await harness.engine.refresh() } }
            group.addTask { await harness.engine.stop(timeout: 1) }
        }
        #expect(await harness.engine.isRunning == false)
        // Commands after stop are ignored rather than crashing.
        await harness.engine.pause([TorrentID(String(repeating: "a", count: 40))!])
        #expect(await harness.engine.allSnapshots().isEmpty)
    }

    @Test("Removing a torrent while updates are in flight never resurrects it")
    func removalDuringUpdates() async throws {
        let harness = EngineHarness(name: "remove-race")
        defer { harness.cleanUp() }
        try await harness.start()
        let (torrent, dir) = try await Self.sampleTorrent("rm")
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = try await harness.engine.add(.torrentFile(torrent.torrentData), options: AddTorrentOptions(savePath: harness.downloads.path))

        let collector = Task { () -> (sawRemoved: Bool, statusAfterRemoval: Bool) in
            var removed = false
            var statusAfter = false
            for await event in harness.engine.events {
                switch event {
                case .removed(let r) where r == id: removed = true; return (removed, statusAfter)
                case .statuses(let list) where removed && list.contains(where: { $0.id == id }): statusAfter = true
                default: break
                }
            }
            return (removed, statusAfter)
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for _ in 0..<50 { await harness.engine.refresh(); try? await Task.sleep(for: .milliseconds(5)) } }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(60))
                await harness.engine.remove([id])
            }
        }
        for _ in 0..<20 { await harness.engine.refresh(); try await Task.sleep(for: .milliseconds(50)) }
        let result = await collector.value
        #expect(result.sawRemoved)
        #expect(!result.statusAfterRemoval)
        #expect(await harness.engine.torrentIDs.contains(id) == false)
        #expect(await harness.engine.snapshot(id) == nil)
        // Resume data for the removed torrent is gone.
        let resume = harness.resumeDirectory.appendingPathComponent("\(id.rawValue).resume")
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: resume.path))
        await harness.stop()
    }

    @Test("A partly downloaded torrent reports its full piece count and no completion date")
    func partialTorrentFigures() async throws {
        let h = EngineHarness(name: "partial")
        defer { h.cleanUp() }
        // A power of two, so no piece spans both files.
        let content = try Fixtures.makeContent(in: h.downloads, name: "Partial", files: [("a.bin", 524_288), ("b.bin", 524_288)], seed: 5)
        let torrent = try await Fixtures.makeTorrent(source: content, tracker: nil, version: .v1)
        try FileManager.default.removeItem(at: content.appendingPathComponent("b.bin"))
        try await h.start()
        var options = AddTorrentOptions(savePath: h.downloads.path)
        options.skipHashCheck = false
        let id = try await h.engine.add(.torrentFile(torrent.torrentData), options: options)

        let partial = try #require(await h.waitUntil(id, timeout: 30) { $0.activity == .downloading && $0.progress > 0 })
        #expect(partial.progress < 1)
        #expect(partial.numPieces == torrent.metadata.numPieces)
        #expect(partial.completedDate == nil)

        // Skipping the missing file leaves nothing to download, so now it is complete.
        await h.engine.setFilePriorities(id, [.normal, .skip])
        let done = try #require(await h.waitUntil(id, timeout: 30) { $0.activity == .finished })
        #expect(done.completedDate != nil)
        #expect(done.numPieces == torrent.metadata.numPieces)

        await h.engine.setFilePriorities(id, [.normal, .normal])
        let resumed = try #require(await h.waitUntil(id, timeout: 30) { $0.activity == .downloading })
        #expect(resumed.completedDate == nil)
        await h.stop()
    }

    @Test("Adding the same torrent twice reports the existing torrent")
    func duplicateAdditions() async throws {
        let harness = EngineHarness(name: "dupes")
        defer { harness.cleanUp() }
        try await harness.start()
        let (torrent, dir) = try await Self.sampleTorrent("dup")
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = try await harness.engine.add(.torrentFile(torrent.torrentData), options: AddTorrentOptions(savePath: harness.downloads.path))
        await #expect(throws: EngineError.duplicate(existing: id)) {
            try await harness.engine.add(.torrentFile(torrent.torrentData), options: AddTorrentOptions(savePath: harness.downloads.path))
        }
        // Same torrent by magnet (v1 hash only) is still detected.
        let magnet = MagnetLink.make(infoHashes: InfoHashes(v1: torrent.metadata.infoHashes.v1, v2: nil), name: nil, trackers: [])
        await #expect(throws: EngineError.duplicate(existing: id)) {
            try await harness.engine.add(.magnet(magnet), options: AddTorrentOptions(savePath: harness.downloads.path))
        }
        // …and by its v2 hash alone.
        let magnet2 = MagnetLink.make(infoHashes: InfoHashes(v1: nil, v2: torrent.metadata.infoHashes.v2), name: nil, trackers: [])
        await #expect(throws: EngineError.duplicate(existing: id)) {
            try await harness.engine.add(.magnet(magnet2), options: AddTorrentOptions(savePath: harness.downloads.path))
        }
        // Concurrent adds of one torrent: exactly one succeeds.
        await harness.engine.remove([id])
        try await Task.sleep(for: .milliseconds(500))
        let outcomes = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    (try? await harness.engine.add(.torrentFile(torrent.torrentData), options: AddTorrentOptions(savePath: harness.downloads.path))) != nil
                }
            }
            return await group.reduce(into: [Bool]()) { $0.append($1) }
        }
        #expect(outcomes.filter { $0 }.count == 1)
        await harness.stop()
    }

    @Test("Torrent creation can be cancelled mid-hash")
    func creationCancellation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cancel-\(UUID().uuidString.prefix(6))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let content = try Fixtures.makeContent(in: dir, name: "large", files: [("big.bin", 64_000_000)])
        var request = TorrentCreationRequest(sourcePath: content.path)
        request.pieceSize = 16 * 1024
        let progressSeen = ProgressBox()
        let task = Task {
            try await TorrentCreator.create(request) { progressSeen.record($0) }
        }
        while progressSeen.value == nil { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        await #expect(throws: EngineError.cancelled) { try await task.value }
        #expect((progressSeen.value?.fraction ?? 1) < 1)
    }

    @Test("Shutdown while resume data is being written leaves a restorable library")
    func shutdownDuringResumeWrites() async throws {
        let harness = EngineHarness(name: "shutdown-resume")
        defer { harness.cleanUp() }
        try await harness.start()
        var ids: [TorrentID] = []
        var dirs: [URL] = []
        for n in 0..<12 {
            let (torrent, dir) = try await Self.sampleTorrent("s\(n)", size: 50_000 + n * 1000)
            dirs.append(dir)
            ids.append(try await harness.engine.add(.torrentFile(torrent.torrentData), options: AddTorrentOptions(savePath: harness.downloads.path)))
        }
        defer { dirs.forEach { try? FileManager.default.removeItem(at: $0) } }
        // Kick off saves and immediately stop: stop() must wait for (or supersede) in-flight writes.
        await harness.engine.saveModifiedResumeData()
        await harness.engine.pause(ids)
        await harness.stop()

        let relaunched = harness.relaunched()
        let report = try await relaunched.start()
        #expect(report.restoredCount == ids.count)
        #expect(report.failures.isEmpty)
        #expect(await relaunched.engine.torrentIDs == Set(ids))
        let tmpFiles = (try? FileManager.default.contentsOfDirectory(atPath: harness.resumeDirectory.path))?.filter { $0.contains(".tmp-") } ?? []
        #expect(tmpFiles.isEmpty, "no half-written temporary files remain")
        await relaunched.stop()
    }

    @Test("Invalid input is rejected with a clear error")
    func invalidInput() async throws {
        let harness = EngineHarness(name: "invalid")
        defer { harness.cleanUp() }
        try await harness.start()
        await #expect(throws: EngineError.self) {
            try await harness.engine.add(.torrentFile(Data("not a torrent".utf8)), options: AddTorrentOptions(savePath: harness.downloads.path))
        }
        await #expect(throws: EngineError.self) {
            try await harness.engine.add(.magnet("magnet:?dn=nohash"), options: AddTorrentOptions(savePath: harness.downloads.path))
        }
        #expect(throws: EngineError.self) { try TorrentInspection.parse(torrentData: Data("d4:infod4:name1:xee".utf8)) }
        await harness.stop()
    }
}

final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var last: TorrentCreator.Progress?
    var value: TorrentCreator.Progress? { lock.withLock { last } }
    func record(_ p: TorrentCreator.Progress) { lock.withLock { last = p } }
}
