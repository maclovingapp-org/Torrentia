import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import TorrentiaEngine
import TorrentiaDomain

/// A long-running local swarm for exercising the real app (UI tests, visual QA, manual
/// smoke tests). It is skipped unless `TORRENTIA_FIXTURE_HOST_DIR` is set, e.g.
///
///   TEST_RUNNER_TORRENTIA_FIXTURE_HOST_DIR=/tmp/torrentia-fixtures xcodebuild test \
///     -scheme TorrentiaIntegration -only-testing:TorrentiaIntegrationTests/FixtureSwarmHost
///
/// Everything is generated locally and legal to share. It serves:
/// * a tracker at /announce, .torrent files at /torrents/<name>.torrent, an RSS feed at /feed.xml
/// * a seeder with a modest upload limit, so transfers are visible for a while
/// and writes `host.json` describing the URLs. Torrents are private, so their info hashes are
/// never announced to the public DHT. It exits when `<dir>/stop` appears or after `TORRENTIA_FIXTURE_HOST_MINUTES` (default 40).
@Suite("Fixture swarm host")
struct FixtureSwarmHost {
    static var directory: String? { ProcessInfo.processInfo.environment["TORRENTIA_FIXTURE_HOST_DIR"] }

    struct HostInfo: Codable {
        var baseURL: String
        var tracker: String
        var feed: String
        var torrents: [String: String]      // name → URL
        var magnets: [String: String]       // name → magnet
    }

    @Test("Host a local swarm for app testing", .enabled(if: FixtureSwarmHost.directory != nil), .timeLimit(.minutes(180)))
    func host() async throws {
        let dir = URL(fileURLWithPath: Self.directory!)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let server = try LocalHTTPServer()
        var config = EngineHarness.fixtureConfiguration()
        config.enableIPv6 = false
        config.uploadLimit = 1_500_000
        let seeder = EngineHarness(name: "fixture-host", root: dir.appendingPathComponent("seeder"), configuration: config)
        try await seeder.start()
        let content = seeder.downloads

        // 1. A multi-file collection (hybrid).
        let collection = try Fixtures.makeContent(in: content, name: "Sample Collection", files: [
            ("Readme.txt", 40_000), ("Data/part-01.bin", 12_000_000), ("Data/part-02.bin", 9_000_000),
            ("Data/part-03.bin", 6_500_000), ("Images/cover.png", 800_000), ("Notes/changelog.txt", 20_000),
        ], seed: 101)
        // 2. A v2-only dataset.
        let dataset = try Fixtures.makeContent(in: content, name: "Open Dataset v2", files: [
            ("dataset.csv", 7_000_000), ("schema.json", 12_000),
        ], seed: 202)
        // 3. A playable video for preview-while-downloading.
        let videoFolder = content.appendingPathComponent("Field Recording", isDirectory: true)
        try FileManager.default.createDirectory(at: videoFolder, withIntermediateDirectories: true)
        try await Self.writeTestVideo(to: videoFolder.appendingPathComponent("Field Recording.mp4"), seconds: 24)
        try Fixtures.bytes(count: 3_000, seed: 3).write(to: videoFolder.appendingPathComponent("Credits.txt"))
        // 4. Content that the Security Center should flag (generated, harmless bytes).
        let risky = try Fixtures.makeContent(in: content, name: "Risky Bundle", files: [
            ("Holiday.mp4.exe", 30_000), ("Setup.app/Contents/MacOS/Setup", 20_000), ("install.command", 2_000),
            (".hidden-config", 1_000), ("Read\u{202E}txt.exe", 3_000), ("Tools/Installer.pkg", 50_000),
        ], seed: 404)

        let torrents: [(String, URL, TorrentCreationRequest.Version)] = [
            ("Sample Collection", collection, .hybrid),
            ("Open Dataset v2", dataset, .v2),
            ("Field Recording", videoFolder, .hybrid),
            ("Risky Bundle", risky, .v1),
        ]
        var info = HostInfo(baseURL: server.baseURL, tracker: server.announceURL, feed: "\(server.baseURL)/feed.xml", torrents: [:], magnets: [:])
        var items: [String] = []
        for (name, source, version) in torrents {
            let created = try await Fixtures.makeTorrent(source: source, tracker: server.announceURL, version: version, pieceSize: 64 * 1024, isPrivate: true)
            let slug = name.replacingOccurrences(of: " ", with: "-")
            server.serve("/torrents/\(slug).torrent", data: created.torrentData, contentType: "application/x-bittorrent")
            try created.torrentData.write(to: dir.appendingPathComponent("\(slug).torrent"))
            info.torrents[name] = "\(server.baseURL)/torrents/\(slug).torrent"
            let magnet = MagnetLink.make(infoHashes: created.metadata.infoHashes, name: name, trackers: [server.announceURL])
            info.magnets[name] = magnet
            _ = try await seeder.engine.add(.torrentFile(created.torrentData), options: AddTorrentOptions(savePath: source.deletingLastPathComponent().path))
            items.append("""
                <item><title>\(name) S01E0\(items.count + 1) 1080p</title><guid>fixture-\(slug)</guid>
                <pubDate>Sat, 26 Sep 2026 1\(items.count):00:00 +0000</pubDate>
                <enclosure url="\(server.baseURL)/torrents/\(slug).torrent" type="application/x-bittorrent" length="\(created.metadata.totalSize)"/></item>
                """)
        }
        let feed = """
            <?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel><title>Torrentia Fixture Feed</title>
            \(items.joined(separator: "\n"))
            <item><title>Weekly Show S02E05 720p</title><guid>fixture-show-205</guid><link>\(info.magnets["Open Dataset v2"]!.replacingOccurrences(of: "&", with: "&amp;"))</link></item>
            <item><title>Weekly Show S02E06 2160p</title><guid>fixture-show-206</guid><description>magnet link: \(info.magnets["Sample Collection"]!.replacingOccurrences(of: "&", with: "&amp;"))</description></item>
            </channel></rss>
            """
        server.serve("/feed.xml", data: Data(feed.utf8), contentType: "application/rss+xml")
        try JSONEncoder().encode(info).write(to: dir.appendingPathComponent("host.json"))
        print("FIXTURE HOST READY \(server.baseURL)")

        let minutes = Double(ProcessInfo.processInfo.environment["TORRENTIA_FIXTURE_HOST_MINUTES"] ?? "") ?? 40
        let deadline = Date().addingTimeInterval(min(170, minutes) * 60)
        let stopFile = dir.appendingPathComponent("stop")
        while Date() < deadline && !FileManager.default.fileExists(atPath: stopFile.path) {
            await seeder.engine.refresh()
            try await Task.sleep(for: .seconds(1))
        }
        await seeder.stop()
        server.stop()
    }

    /// Writes an H.264 MP4 with moving colour bars and a frame counter (the moov atom is at the
    /// end, as with many real files, which exercises tail-piece prioritisation).
    static func writeTestVideo(to url: URL, seconds: Int) async throws {
        try? FileManager.default.removeItem(at: url)
        let width = 640, height = 360, fps = 30
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<(seconds * fps) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard let pool = adaptor.pixelBufferPool else { break }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            let colors: [(UInt8, UInt8, UInt8)] = [(191, 102, 25), (60, 170, 70), (40, 150, 200), (160, 60, 170), (230, 200, 40), (90, 90, 90)]
            for y in 0..<height {
                for x in 0..<width {
                    let bar = ((x + frame * 4) / (width / 6)) % colors.count
                    var (b, g, r) = colors[bar]
                    if y > height - 40 && x < (frame * width) / (seconds * fps) { (b, g, r) = (255, 255, 255) }
                    // A noisy band keeps the bitrate realistic, so previews genuinely stream.
                    if y > 120 && y < 240 {
                        let n = UInt8(truncatingIfNeeded: (x &* 2_654_435_761 ^ y &* 40_503 ^ frame &* 97) >> 3)
                        (b, g, r) = (n, n &+ 40, n &+ 80)
                    }
                    let p = base + y * stride + x * 4
                    p[0] = b; p[1] = g; p[2] = r; p[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
