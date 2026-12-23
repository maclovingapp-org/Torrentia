import Foundation
import Testing
@testable import TorrentiaEngine
import TorrentiaDomain
import TorrentiaPersistence

/// End-to-end transfers between two real libtorrent sessions on loopback, coordinated by a
/// local HTTP tracker. All content is generated locally and deterministic.
@Suite("Transfers", .serialized)
struct TransferTests {

    /// Seeds `content` from one engine and downloads it with another; returns the leecher's torrent id.
    static func seedAndLeech(version: TorrentCreationRequest.Version, files: [(String, Int)]) async throws {
        let tracker = try LocalHTTPServer()
        let seeder = EngineHarness(name: "seed-\(version.rawValue)")
        let leecher = EngineHarness(name: "leech-\(version.rawValue)")
        defer { seeder.cleanUp(); leecher.cleanUp(); tracker.stop() }

        let content = try Fixtures.makeContent(in: seeder.downloads, name: "Fixture-\(version.rawValue)", files: files)
        let created = try await Fixtures.makeTorrent(source: content, tracker: tracker.announceURL, version: version)
        #expect(created.metadata.protocolVersion == (version == .hybrid ? .hybrid : version == .v1 ? .v1 : .v2))

        try await seeder.start()
        try await leecher.start()

        var seedOptions = AddTorrentOptions(savePath: seeder.downloads.path)
        seedOptions.skipHashCheck = false
        let seedID = try await seeder.engine.add(.torrentFile(created.torrentData), options: seedOptions)
        let seeded = await seeder.waitUntil(seedID, timeout: 30) { $0.activity == .seeding }
        #expect(seeded != nil, "seeder should verify existing data and start seeding")

        let leechID = try await leecher.engine.add(.torrentFile(created.torrentData),
                                                   options: AddTorrentOptions(savePath: leecher.downloads.path))
        #expect(leechID == seedID)
        let done = await leecher.waitUntil(leechID, timeout: 90) { $0.activity == .seeding && $0.progress >= 1 }
        #expect(done != nil, "leecher should complete the download")

        for (relative, _) in files {
            let a = content.appendingPathComponent(relative)
            let b = leecher.downloads.appendingPathComponent(content.lastPathComponent).appendingPathComponent(relative)
            #expect(Fixtures.filesEqual(a, b), "\(relative) must match byte-for-byte")
        }
        await seeder.stop()
        await leecher.stop()
    }

    @Test("v1 torrent transfers completely")
    func v1Transfer() async throws {
        try await Self.seedAndLeech(version: .v1, files: [("a.bin", 300_000), ("sub/b.bin", 123_457)])
    }

    @Test("v2 torrent transfers completely")
    func v2Transfer() async throws {
        try await Self.seedAndLeech(version: .v2, files: [("a.bin", 250_000), ("c/d.bin", 70_001)])
    }

    @Test("Hybrid torrent transfers completely")
    func hybridTransfer() async throws {
        try await Self.seedAndLeech(version: .hybrid, files: [("one.bin", 200_000), ("two/three.bin", 99_999)])
    }
}
