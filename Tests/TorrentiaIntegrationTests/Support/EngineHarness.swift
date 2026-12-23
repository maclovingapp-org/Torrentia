import Foundation
import Testing
@testable import TorrentiaEngine
import TorrentiaDomain
import TorrentiaPersistence

/// A self-contained engine running on loopback, with its own temporary state directory.
final class EngineHarness: @unchecked Sendable {
    let root: URL
    let resumeDirectory: URL
    let downloads: URL
    let engine: TorrentEngine
    let name: String

    static func fixtureConfiguration() -> EngineConfiguration {
        var c = EngineConfiguration()
        c.bindInterface = "127.0.0.1"
        c.enableIPv6 = false
        c.enableDHT = false
        c.enableLSD = false
        c.enableUPnP = false
        c.enableNATPMP = false
        c.allowMultipleConnectionsPerIP = true
        c.localFixtureMode = true
        c.maxActiveDownloads = 20
        c.maxActiveSeeds = 20
        c.maxActiveTorrents = 40
        c.dontCountSlowTorrents = false
        c.encryption = .preferred
        return c
    }

    init(name: String, root: URL? = nil, configuration: EngineConfiguration = EngineHarness.fixtureConfiguration()) {
        self.name = name
        self.root = root ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("torrentia-it-\(name)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        resumeDirectory = self.root.appendingPathComponent("State", isDirectory: true)
        downloads = self.root.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        engine = TorrentEngine(resumeStore: ResumeDataStore(directory: resumeDirectory), configuration: configuration,
                               appVersion: SemanticVersion(major: 1, minor: 0, patch: 0))
    }

    /// A new engine instance over the same state directory ("app relaunch").
    func relaunched(configuration: EngineConfiguration = EngineHarness.fixtureConfiguration()) -> EngineHarness {
        EngineHarness(name: name, root: root, configuration: configuration)
    }

    @discardableResult
    func start() async throws -> EngineStartReport {
        try await engine.start(listenPort: 0)
    }

    func stop() async { await engine.stop(timeout: 3) }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    /// Polls the engine (driving status updates) until `condition` holds or the timeout expires.
    @discardableResult
    func waitUntil(_ id: TorrentID, timeout: TimeInterval = 60, _ condition: (TorrentSnapshot) -> Bool) async -> TorrentSnapshot? {
        let deadline = Date().addingTimeInterval(timeout)
        var last: TorrentSnapshot?
        while Date() < deadline {
            await engine.refresh()
            if let s = await engine.snapshot(id) {
                last = s
                if condition(s) { return s }
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        if let last, condition(last) { return last }
        return nil
    }
}

/// Deterministic fixture content and torrents.
enum Fixtures {
    /// Pseudo-random but reproducible bytes (xorshift), so hashes are stable across runs.
    static func bytes(count: Int, seed: UInt64) -> Data {
        var state = seed | 1
        var data = Data(count: count)
        data.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            var i = 0
            while i < count {
                state ^= state << 13; state ^= state >> 7; state ^= state << 17
                var word = state
                for _ in 0..<8 where i < count { p[i] = UInt8(truncatingIfNeeded: word); word >>= 8; i += 1 }
            }
        }
        return data
    }

    /// Creates a content folder with several files and returns its URL.
    @discardableResult
    static func makeContent(in directory: URL, name: String, files: [(String, Int)], seed: UInt64 = 42) throws -> URL {
        let root = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (index, (relative, size)) in files.enumerated() {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes(count: size, seed: seed &+ UInt64(index) &* 7919).write(to: url)
        }
        return root
    }

    static func makeTorrent(source: URL, tracker: String?, version: TorrentCreationRequest.Version,
                            pieceSize: Int = 16 * 1024, webSeeds: [String] = [], isPrivate: Bool = false) async throws -> TorrentCreationResult {
        var request = TorrentCreationRequest(sourcePath: source.path)
        request.isPrivate = isPrivate
        request.version = version
        request.pieceSize = pieceSize
        request.trackers = tracker.map { [TrackerEntry(url: $0, tier: 0)] } ?? []
        request.webSeeds = webSeeds
        request.includeCreationDate = false
        return try await TorrentCreator.create(request) { _ in }
    }

    static func filesEqual(_ a: URL, _ b: URL) -> Bool {
        guard let da = try? Data(contentsOf: a), let db = try? Data(contentsOf: b) else { return false }
        return da == db
    }
}
