import Foundation
import Testing
@testable import TorrentiaEngine
import TorrentiaDomain
import TorrentiaPersistence

/// Scenario tests over real sessions: magnets, pause/resume, relaunch, corruption, file
/// selection, sequential mode, queueing, rate limits, peer exchange and web seeds.
@Suite("Swarm scenarios", .serialized)
struct SwarmScenarioTests {

    struct Swarm {
        let tracker: LocalHTTPServer
        let seeder: EngineHarness
        let leecher: EngineHarness
        let content: URL
        let torrent: TorrentCreationResult
        let id: TorrentID

        func tearDown() async {
            await seeder.stop(); await leecher.stop()
            seeder.cleanUp(); leecher.cleanUp(); tracker.stop()
        }
    }

    static func makeSwarm(_ name: String, files: [(String, Int)] = [("movie.bin", 2_000_000), ("extras/notes.bin", 300_000)],
                          leecherConfig: EngineConfiguration = EngineHarness.fixtureConfiguration(),
                          version: TorrentCreationRequest.Version = .hybrid) async throws -> Swarm {
        let tracker = try LocalHTTPServer()
        let seeder = EngineHarness(name: "\(name)-seed")
        let leecher = EngineHarness(name: "\(name)-leech", configuration: leecherConfig)
        let content = try Fixtures.makeContent(in: seeder.downloads, name: name, files: files, seed: UInt64(name.hashValue & 0xFFFF))
        let torrent = try await Fixtures.makeTorrent(source: content, tracker: tracker.announceURL, version: version)
        try await seeder.start()
        try await leecher.start()
        let id = try await seeder.engine.add(.torrentFile(torrent.torrentData), options: AddTorrentOptions(savePath: seeder.downloads.path))
        _ = await seeder.waitUntil(id, timeout: 30) { $0.activity == .seeding }
        return Swarm(tracker: tracker, seeder: seeder, leecher: leecher, content: content, torrent: torrent, id: id)
    }

    // MARK: Magnet

    @Test("Magnet link fetches metadata from peers and completes")
    func magnetMetadataExchange() async throws {
        let swarm = try await Self.makeSwarm("magnet")
        let magnet = MagnetLink.make(infoHashes: swarm.torrent.metadata.infoHashes, name: "magnet", trackers: [swarm.tracker.announceURL])
        let id = try await swarm.leecher.engine.add(.magnet(magnet), options: AddTorrentOptions(savePath: swarm.leecher.downloads.path))
        #expect(id == swarm.id)
        let withMetadata = await swarm.leecher.waitUntil(id, timeout: 60) { $0.hasMetadata }
        #expect(withMetadata != nil, "metadata should arrive from the seeder via ut_metadata")
        let metadata = await swarm.leecher.engine.metadata(id)
        #expect(metadata?.files.filter { !$0.attributes.contains(.padFile) }.count == 2)
        let done = await swarm.leecher.waitUntil(id, timeout: 90) { $0.progress >= 1 }
        #expect(done != nil)
        await swarm.tearDown()
    }

    // MARK: Pause / resume

    @Test("Pausing stops transfer and resuming completes it")
    func pauseAndResume() async throws {
        var config = EngineHarness.fixtureConfiguration()
        config.downloadLimit = 300_000
        let swarm = try await Self.makeSwarm("pause", files: [("big.bin", 3_000_000)], leecherConfig: config)
        let id = try await swarm.leecher.engine.add(.torrentFile(swarm.torrent.torrentData),
                                                    options: AddTorrentOptions(savePath: swarm.leecher.downloads.path))
        let started = await swarm.leecher.waitUntil(id, timeout: 30) { $0.wantedDoneBytes > 0 }
        #expect(started != nil)
        await swarm.leecher.engine.pause([id])
        let paused = await swarm.leecher.waitUntil(id, timeout: 15) { $0.activity == .paused }
        #expect(paused != nil)
        // A graceful pause lets in-flight block requests land; after that, nothing moves.
        try await Task.sleep(for: .seconds(2))
        await swarm.leecher.engine.refresh()
        let settled = await swarm.leecher.engine.snapshot(id)?.wantedDoneBytes ?? 0
        try await Task.sleep(for: .seconds(3))
        await swarm.leecher.engine.refresh()
        let stillPaused = await swarm.leecher.engine.snapshot(id)
        #expect(stillPaused?.activity == .paused)
        #expect(stillPaused?.downloadRate == 0)
        #expect((stillPaused?.wantedDoneBytes ?? 0) - settled <= 16_384, "no progress while paused")
        #expect(stillPaused?.progress ?? 1 < 1)

        await swarm.leecher.engine.apply(EngineHarness.fixtureConfiguration())   // lift the limit
        await swarm.leecher.engine.resume([id])
        let done = await swarm.leecher.waitUntil(id, timeout: 90) { $0.progress >= 1 }
        #expect(done != nil)
        await swarm.tearDown()
    }

    // MARK: Relaunch and recovery

    @Test("Relaunch restores torrents and progress from resume data")
    func relaunchRestoresResumeData() async throws {
        var config = EngineHarness.fixtureConfiguration()
        config.downloadLimit = 400_000
        let swarm = try await Self.makeSwarm("relaunch", files: [("big.bin", 3_000_000)], leecherConfig: config)
        let id = try await swarm.leecher.engine.add(.torrentFile(swarm.torrent.torrentData),
                                                    options: AddTorrentOptions(savePath: swarm.leecher.downloads.path))
        let partial = await swarm.leecher.waitUntil(id, timeout: 30) { $0.progress > 0.2 }
        #expect(partial != nil)
        await swarm.leecher.engine.pause([id])
        _ = await swarm.leecher.waitUntil(id, timeout: 10) { $0.activity == .paused }
        let progressBefore = await swarm.leecher.engine.snapshot(id)?.wantedDoneBytes ?? 0
        await swarm.leecher.stop()

        let relaunched = swarm.leecher.relaunched()
        let report = try await relaunched.start()
        #expect(report.restoredCount == 1)
        #expect(report.failures.isEmpty)
        let restored = await relaunched.waitUntil(id, timeout: 30) { !$0.activity.isChecking && $0.hasMetadata }
        #expect(restored?.activity == .paused, "user-paused state survives relaunch")
        #expect((restored?.wantedDoneBytes ?? 0) >= progressBefore - 16_384, "progress survives relaunch without a full recheck")
        await relaunched.engine.apply(EngineHarness.fixtureConfiguration())
        await relaunched.engine.resume([id])
        let done = await relaunched.waitUntil(id, timeout: 90) { $0.progress >= 1 }
        #expect(done != nil)
        await relaunched.stop()
        await swarm.tearDown()
    }

    @Test("Damaged resume file is preserved and recovered from the last-known-good backup")
    func corruptResumeRecovery() async throws {
        let swarm = try await Self.makeSwarm("corrupt-resume", files: [("f.bin", 500_000)])
        let id = try await swarm.leecher.engine.add(.torrentFile(swarm.torrent.torrentData),
                                                    options: AddTorrentOptions(savePath: swarm.leecher.downloads.path))
        _ = await swarm.leecher.waitUntil(id, timeout: 60) { $0.progress >= 1 }
        // Two saves so that a backup exists, then damage the primary.
        await swarm.leecher.engine.saveModifiedResumeData()
        try await Task.sleep(for: .seconds(1))
        await swarm.leecher.stop()
        let primary = swarm.leecher.resumeDirectory.appendingPathComponent("\(id.rawValue).resume")
        let backup = swarm.leecher.resumeDirectory.appendingPathComponent("\(id.rawValue).resume.bak")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try FileManager.default.copyItem(at: primary, to: backup)
        }
        try Data("d8:garbage".utf8).write(to: primary)   // truncated: fails validation

        let relaunched = swarm.leecher.relaunched()
        let report = try await relaunched.start()
        #expect(report.restoredCount == 1, "torrent list must not be silently discarded")
        #expect(report.recoveries.contains { $0.outcome == .restoredFromBackup })
        let corruptDir = swarm.leecher.resumeDirectory.appendingPathComponent("Corrupt")
        let preserved = (try? FileManager.default.contentsOfDirectory(atPath: corruptDir.path)) ?? []
        #expect(!preserved.isEmpty, "the damaged file is kept for diagnosis")
        let restored = await relaunched.waitUntil(id, timeout: 30) { $0.progress >= 1 }
        #expect(restored != nil)
        await relaunched.stop()
        await swarm.tearDown()
    }

    // MARK: File selection

    @Test("Skipped files are not downloaded and the torrent finishes")
    func fileSelection() async throws {
        let swarm = try await Self.makeSwarm("selection", files: [("keep.bin", 400_000), ("skip.bin", 1_500_000)], version: .v2)
        let meta = swarm.torrent.metadata
        let priorities = meta.files.map { $0.path.hasSuffix("skip.bin") ? FilePriority.skip : .normal }
        var options = AddTorrentOptions(savePath: swarm.leecher.downloads.path)
        options.filePriorities = priorities
        let id = try await swarm.leecher.engine.add(.torrentFile(swarm.torrent.torrentData), options: options)
        let finished = await swarm.leecher.waitUntil(id, timeout: 60) { $0.activity == .finished || ($0.wantedDoneBytes >= $0.wantedBytes && $0.wantedBytes > 0) }
        #expect(finished != nil)
        #expect((finished?.wantedBytes ?? 0) < (finished?.totalBytes ?? 0), "wanted size excludes the skipped file")
        let files = await swarm.leecher.engine.files(id) ?? []
        let skipped = files.first { $0.path.hasSuffix("skip.bin") }
        #expect(skipped?.priority == .skip)
        #expect((skipped?.downloaded ?? 0) < (skipped?.size ?? 1), "skipped file stays incomplete")
        let kept = swarm.leecher.downloads.appendingPathComponent("selection/keep.bin")
        #expect(Fixtures.filesEqual(kept, swarm.content.appendingPathComponent("keep.bin")))
        await swarm.tearDown()
    }

    // MARK: Sequential

    @Test("Sequential mode downloads pieces in order")
    func sequentialDownload() async throws {
        var config = EngineHarness.fixtureConfiguration()
        config.downloadLimit = 250_000
        let swarm = try await Self.makeSwarm("sequential", files: [("video.bin", 3_000_000)], leecherConfig: config, version: .v1)
        var options = AddTorrentOptions(savePath: swarm.leecher.downloads.path)
        options.startMode = .sequential
        let id = try await swarm.leecher.engine.add(.torrentFile(swarm.torrent.torrentData), options: options)
        let partway = await swarm.leecher.waitUntil(id, timeout: 30) { $0.progress > 0.25 && $0.progress < 0.9 }
        #expect(partway?.isSequential == true)
        let map = await swarm.leecher.engine.pieceMap(id)
        #expect(map != nil)
        if let map {
            // Sequential picking completes a contiguous prefix; pieces in flight follow it in
            // order. Only a handful of BEP 6 "allowed fast" pieces may complete out of order.
            // (Rarest-first against a single seed would scatter completions across the file.)
            let prefix = map.states.prefix { $0 == PieceMap.State.have.rawValue }.count
            let outOfOrder = map.states.dropFirst(prefix).filter { $0 == PieceMap.State.have.rawValue }.count
            #expect(prefix > 0)
            #expect(outOfOrder <= 10, "prefix \(prefix), out-of-order completions \(outOfOrder)")
            let downloading = map.states.indices.filter { map.states[$0] == PieceMap.State.downloading.rawValue }
            if let first = downloading.first {
                #expect(first == prefix || map.states[prefix] != PieceMap.State.missing.rawValue, "the next piece after the prefix is being fetched")
            }
            #expect(map.state(at: 0) == .have)
        }
        await swarm.tearDown()
    }

    // MARK: Verification

    @Test("Recheck detects corruption and the damaged piece is downloaded again")
    func verificationAndCorruptionRecovery() async throws {
        let swarm = try await Self.makeSwarm("verify", files: [("data.bin", 800_000)], version: .v1)
        let id = try await swarm.leecher.engine.add(.torrentFile(swarm.torrent.torrentData),
                                                    options: AddTorrentOptions(savePath: swarm.leecher.downloads.path))
        _ = await swarm.leecher.waitUntil(id, timeout: 60) { $0.progress >= 1 }
        await swarm.leecher.engine.pause([id])
        _ = await swarm.leecher.waitUntil(id, timeout: 10) { $0.activity == .paused }

        // Corrupt 4 KiB in the middle of the file.
        let file = swarm.leecher.downloads.appendingPathComponent("verify/data.bin")
        let handle = try FileHandle(forUpdating: file)
        try handle.seek(toOffset: 400_000)
        try handle.write(contentsOf: Data(repeating: 0xAB, count: 4096))
        try handle.close()

        await swarm.leecher.engine.recheck([id])
        let rechecked = await swarm.leecher.waitUntil(id, timeout: 30) { !$0.activity.isChecking && $0.progress < 1 }
        #expect(rechecked != nil, "recheck should find the damaged piece")
        await swarm.leecher.engine.resume([id])
        // In this two-node swarm the leecher previously disconnected from the seeder as a
        // fellow seed, and pausing sent the tracker "stopped". Whichever announce lands first,
        // re-announcing both sides while they're unconnected lets them find each other again.
        var repaired: TorrentSnapshot?
        for _ in 0..<9 where repaired == nil {
            if (await swarm.leecher.engine.snapshot(id))?.connectedPeers ?? 0 == 0 {
                await swarm.leecher.engine.reannounce([id])
                await swarm.seeder.engine.reannounce([swarm.id])
            }
            repaired = await swarm.leecher.waitUntil(id, timeout: 10) { $0.progress >= 1 }
        }
        let finalState = await swarm.leecher.engine.snapshot(id)
        #expect(repaired != nil, "final state: \(String(describing: finalState?.activity)) progress \(finalState?.progress ?? -1) peers \(finalState?.connectedPeers ?? -1) error \(finalState?.errorMessage ?? "none")")
        #expect(Fixtures.filesEqual(file, swarm.content.appendingPathComponent("data.bin")))
        await swarm.tearDown()
    }

    // MARK: Queue

    @Test("Download queue limits active torrents and honours reordering")
    func queueBehavior() async throws {
        let tracker = try LocalHTTPServer()
        let seeder = EngineHarness(name: "queue-seed")
        var config = EngineHarness.fixtureConfiguration()
        config.maxActiveDownloads = 1
        config.maxActiveTorrents = 2
        config.downloadLimit = 150_000
        let leecher = EngineHarness(name: "queue-leech", configuration: config)
        defer { seeder.cleanUp(); leecher.cleanUp(); tracker.stop() }
        try await seeder.start(); try await leecher.start()

        var ids: [TorrentID] = []
        var torrents: [Data] = []
        for n in 0..<3 {
            let content = try Fixtures.makeContent(in: seeder.downloads, name: "q\(n)", files: [("f.bin", 1_200_000)], seed: UInt64(900 + n))
            let t = try await Fixtures.makeTorrent(source: content, tracker: tracker.announceURL, version: .v1)
            let sid = try await seeder.engine.add(.torrentFile(t.torrentData), options: AddTorrentOptions(savePath: seeder.downloads.path))
            _ = await seeder.waitUntil(sid, timeout: 20) { $0.activity == .seeding }
            torrents.append(t.torrentData)
        }
        for data in torrents {
            ids.append(try await leecher.engine.add(.torrentFile(data), options: AddTorrentOptions(savePath: leecher.downloads.path)))
        }
        // Give the auto-manager a few ticks.
        try await Task.sleep(for: .seconds(4))
        await leecher.engine.refresh()
        var snaps: [TorrentSnapshot] = []
        for id in ids { if let s = await leecher.engine.snapshot(id) { snaps.append(s) } }
        let downloading = snaps.filter { $0.activity == .downloading }
        let queued = snaps.filter { $0.activity == .queued }
        #expect(downloading.count == 1, "only one active download allowed, got \(snaps.map(\.activity))")
        #expect(queued.count == 2)
        #expect(snaps.map(\.queuePosition).sorted() == [0, 1, 2])

        // Move the last one to the top of the queue.
        let last = snaps.max { $0.queuePosition < $1.queuePosition }!.id
        await leecher.engine.refresh()
        _ = await leecher.engine.allSnapshots()
        await leecher.engine.move([last], .top)
        let moved = await leecher.waitUntil(last, timeout: 10) { $0.queuePosition == 0 }
        #expect(moved != nil)
        await seeder.stop(); await leecher.stop()
    }

    // MARK: Rate limit

    @Test("Global download limit caps transfer rate")
    func rateLimit() async throws {
        var config = EngineHarness.fixtureConfiguration()
        config.downloadLimit = 200_000
        let swarm = try await Self.makeSwarm("ratelimit", files: [("big.bin", 4_000_000)], leecherConfig: config, version: .v1)
        let id = try await swarm.leecher.engine.add(.torrentFile(swarm.torrent.torrentData),
                                                    options: AddTorrentOptions(savePath: swarm.leecher.downloads.path))
        _ = await swarm.leecher.waitUntil(id, timeout: 30) { $0.wantedDoneBytes > 200_000 }
        try await Task.sleep(for: .seconds(2))
        let rate = await Self.averageRate(swarm.leecher, id, seconds: 4)
        #expect(rate < 200_000 * 1.25, "measured \(Int(rate)) B/s against a 200 kB/s limit")
        #expect(rate > 100_000, "transfer should still progress (\(Int(rate)) B/s)")

        // A per-torrent limit applies on top of the global one.
        await swarm.leecher.engine.setLimits([id], download: 60_000, upload: 0)
        #expect(await swarm.leecher.engine.snapshot(id)?.downloadLimit == 60_000)
        // Let blocks requested at the old rate drain, then measure verified throughput.
        try await Task.sleep(for: .seconds(5))
        await swarm.leecher.engine.refresh()
        let before = await swarm.leecher.engine.snapshot(id)?.wantedDoneBytes ?? 0
        let started = Date()
        try await Task.sleep(for: .seconds(8))
        await swarm.leecher.engine.refresh()
        let after = await swarm.leecher.engine.snapshot(id)?.wantedDoneBytes ?? 0
        let limited = Double(after - before) / Date().timeIntervalSince(started)
        #expect(limited < 60_000 * 1.3, "per-torrent limit: measured \(Int(limited)) B/s")
        #expect(limited > 20_000)
        await swarm.tearDown()
    }

    /// Mean of libtorrent's payload download rate sampled every half second.
    static func averageRate(_ h: EngineHarness, _ id: TorrentID, seconds: Int) async -> Double {
        var samples: [Int64] = []
        for _ in 0..<(seconds * 2) {
            await h.engine.refresh()
            if let s = await h.engine.snapshot(id) { samples.append(s.downloadRate) }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return samples.isEmpty ? 0 : Double(samples.reduce(0, +)) / Double(samples.count)
    }

    // MARK: Peer exchange

    @Test("Peer exchange introduces peers that the tracker never told us about")
    func peerExchange() async throws {
        // Keep the first leecher downloading (and so connected to the seeder) for over a minute.
        var slow = EngineHarness.fixtureConfiguration()
        slow.downloadLimit = 40_000
        let swarm = try await Self.makeSwarm("pex", files: [("p.bin", 4_000_000)], leecherConfig: slow, version: .v1)
        // A second leecher that uses no tracker: it only knows the first leecher, directly.
        let second = EngineHarness(name: "pex-second")
        defer { second.cleanUp() }
        try await second.start()
        let firstID = try await swarm.leecher.engine.add(.torrentFile(swarm.torrent.torrentData),
                                                         options: AddTorrentOptions(savePath: swarm.leecher.downloads.path))
        _ = await swarm.leecher.waitUntil(firstID, timeout: 30) { $0.connectedPeers > 0 }

        let magnet = MagnetLink.make(infoHashes: swarm.torrent.metadata.infoHashes, name: "pex", trackers: [])
        let id = try await second.engine.add(.magnet(magnet), options: AddTorrentOptions(savePath: second.downloads.path))
        let leecherPort = await swarm.leecher.engine.currentListenStatus.listenPort
        await second.engine.connectPeer(id, address: "127.0.0.1", port: leecherPort)

        // ut_pex messages go out about once a minute.
        var sawPEX = false
        let deadline = Date().addingTimeInterval(100)
        while Date() < deadline && !sawPEX {
            let peers = await second.engine.peers(id) ?? []
            sawPEX = peers.contains { $0.sources.contains(.pex) }
            if !sawPEX {
                await second.engine.connectPeer(id, address: "127.0.0.1", port: leecherPort)
                try await Task.sleep(for: .seconds(2))
            }
        }
        #expect(sawPEX, "a peer learned through ut_pex should appear")
        await second.stop()
        await swarm.tearDown()
    }

    // MARK: Web seed

    @Test("Web seed (BEP 19) serves the whole torrent with no peers")
    func webSeed() async throws {
        let server = try LocalHTTPServer()
        let leecher = EngineHarness(name: "webseed")
        defer { leecher.cleanUp(); server.stop() }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("ws-\(UUID().uuidString.prefix(6))")
        let content = try Fixtures.makeContent(in: staging, name: "ws", files: [("single.bin", 700_000)])
        let file = content.appendingPathComponent("single.bin")
        let torrent = try await Fixtures.makeTorrent(source: file, tracker: nil, version: .v1,
                                                     webSeeds: ["\(server.baseURL)/files/single.bin"])
        server.serve("/files/single.bin", data: try Data(contentsOf: file))
        try await leecher.start()
        let id = try await leecher.engine.add(.torrentFile(torrent.torrentData), options: AddTorrentOptions(savePath: leecher.downloads.path))
        let done = await leecher.waitUntil(id, timeout: 60) { $0.progress >= 1 }
        #expect(done != nil)
        #expect(Fixtures.filesEqual(leecher.downloads.appendingPathComponent("single.bin"), file))
        await leecher.stop()
        try? FileManager.default.removeItem(at: staging)
    }
}
