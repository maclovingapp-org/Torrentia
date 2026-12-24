import Foundation
import Testing
import TorrentEngineBridge
@testable import TorrentiaEngine
import TorrentiaDomain
import TorrentiaPersistence

/// Input anyone can send, and very large torrents, through the real engine.
@Suite("Hostile and very large input", .serialized)
struct HostileInputIntegrationTests {
    /// Physical memory of this process in MB.
    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// A v1 torrent with `count` one-byte files. `name` goes in front of every path.
    static func torrent(name: String, count: Int) -> Data {
        var info = Data("d5:filesl".utf8)
        for i in 0..<count {
            let file = String(i)
            info += Data("d6:lengthi1e4:pathl\(file.utf8.count):\(file)ee".utf8)
        }
        info += Data("e4:name\(name.utf8.count):\(name)12:piece lengthi16384e6:pieces".utf8)
        let pieces = (count + 16383) / 16384 * 20
        info += Data("\(pieces):".utf8) + Data(repeating: 7, count: pieces) + Data("e".utf8)
        return Data("d4:info".utf8) + info + Data("e".utf8)
    }

    @Test("A huge name repeated over many files doesn't multiply in memory")
    func longNameBomb() throws {
        // 1 MB name × 20,000 files: 20 GB if every raw path were kept in full.
        let data = Self.torrent(name: String(repeating: "n", count: 1_000_000), count: 20_000)
        let before = Self.footprint()
        let metadata = try TorrentInspection.parse(torrentData: data)
        print("PERF bomb: \(Self.footprint() - before) MB for a \(data.count / 1024) KB torrent")
        #expect(metadata.files.count == 20_000)
        #expect(metadata.files.allSatisfy { $0.rawPath.utf8.count < 3_000 })
        #expect(Self.footprint() - before < 1_000)
        #expect(SecurityInspector.inspect(files: metadata.files).findings.contains { $0.kind == .unsafeName })
    }

    @Test("Random damage to a torrent file never crashes the parser")
    func mutations() throws {
        let original = Self.torrent(name: "fuzz", count: 30)
        var random = SystemRandomNumberGenerator()
        for _ in 0..<5_000 {
            var data = original
            for _ in 0..<Int.random(in: 1...6, using: &random) {
                let i = Int.random(in: 0..<data.count, using: &random)
                switch Int.random(in: 0..<3, using: &random) {
                case 0: data[i] = UInt8.random(in: 0...255, using: &random)
                case 1: data.remove(at: i)
                default: data.insert(contentsOf: "99999999".utf8, at: i)
                }
            }
            _ = try? TorrentInspection.parse(torrentData: data)
            _ = try? TorrentFileSummary.parse(data)
        }
    }

    @Test("One file's path is found without describing every file; a bad index is ignored")
    func filePath() async throws {
        let harness = EngineHarness(name: "filepath")
        defer { harness.cleanUp() }
        try await harness.start()
        var options = AddTorrentOptions(savePath: harness.downloads.path)
        options.startMode = .paused
        let id = try await harness.engine.add(.torrentFile(Self.torrent(name: "big", count: 10_000)), options: options)
        #expect(await harness.engine.filePath(id, index: 42) == "big/42")
        #expect(await harness.engine.filePath(id, index: -1) == nil)
        #expect(await harness.engine.filePath(id, index: 10_000) == nil)
        await harness.engine.renameFile(id, index: -1, to: "x")
        await harness.engine.renameFile(id, index: 1 << 40, to: "x")
        await harness.engine.renameFile(id, index: 7, to: "big/seven")
        for _ in 0..<50 where await harness.engine.filePath(id, index: 7) != "big/seven" { try await Task.sleep(for: .milliseconds(50)) }
        #expect(await harness.engine.filePath(id, index: 7) == "big/seven")

        let clock = ContinuousClock()
        let all = await clock.measure { for _ in 0..<10 { _ = await harness.engine.files(id) } } / 10
        let one = await clock.measure { for i in 0..<100 { _ = await harness.engine.filePath(id, index: i) } } / 100
        print("PERF per finished file in a 10,000-file torrent: files() \(all), filePath() \(one)")
        #expect(one < all)
        await harness.stop()
    }

    @Test("Limits set by the balancer don't rewrite resume files")
    func balancerLimits() async throws {
        let harness = EngineHarness(name: "balancer")
        defer { harness.cleanUp() }
        try await harness.start()
        var options = AddTorrentOptions(savePath: harness.downloads.path)
        options.startMode = .paused
        let id = try await harness.engine.add(.torrentFile(Self.torrent(name: "b", count: 3)), options: options)
        let file = harness.resumeDirectory.appendingPathComponent("\(id.rawValue).resume")
        func modified() -> Date? { (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date }
        for _ in 0..<100 where modified() == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(3))
        let first = try #require(modified())
        await harness.engine.setLimits([id], download: 50_000, upload: 1_000, persist: false)
        try await Task.sleep(for: .seconds(3))
        #expect(modified() == first)
        #expect(await harness.engine.snapshot(id)?.downloadLimit == 50_000)
        await harness.engine.setLimits([id], download: 60_000, upload: 1_000)
        for _ in 0..<60 where modified() == first { try await Task.sleep(for: .milliseconds(100)) }
        #expect(modified() != first)
        await harness.stop()
    }

    @Test("Downloads stop at their size limit")
    func boundedDownload() async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        server.serve("/ok", data: Data(repeating: 1, count: 100_000))
        server.serve("/big", data: Data(repeating: 1, count: 3_000_000))
        let session = URLSession(configuration: .ephemeral)
        let ok = try await BoundedDownload.data(for: URLRequest(url: URL(string: server.baseURL + "/ok")!), session: session, limit: 100_000)
        #expect(ok.0.count == 100_000)
        await #expect(throws: URLError.self) {
            try await BoundedDownload.data(for: URLRequest(url: URL(string: server.baseURL + "/big")!), session: session, limit: 100_000)
        }
    }

    @Test("Blocklists: an endless line is skipped, the rules around it still load; 300,000 rules load")
    func blocklist() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("blocklist-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        var data = Data("A:1.2.3.0-1.2.3.255\n".utf8)
        data += Data(repeating: UInt8(ascii: "x"), count: 60_000_000)
        data += Data("\nB:5.6.7.0-5.6.7.255\n".utf8)
        try data.write(to: url)
        #expect(try BlocklistLoader.parse(fileAt: url).ruleCount == 2)

        var list = ""
        for i in 0..<300_000 { list += "Some Organisation, Inc \(i):\(i >> 16 & 255).\(i >> 8 & 255).\(i & 255).0-\(i >> 16 & 255).\(i >> 8 & 255).\(i & 255).255\n" }
        try Data(list.utf8).write(to: url)
        var rules = 0
        let elapsed = try ContinuousClock().measure { rules = try BlocklistLoader.parse(fileAt: url).ruleCount }
        print("PERF blocklist: 300,000 P2P rules in \(elapsed)")
        #expect(rules == 300_000)
    }
}
