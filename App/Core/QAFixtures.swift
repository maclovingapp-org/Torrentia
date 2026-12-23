import Foundation
import os
import TorrentiaDomain
import TorrentiaEngine

/// Generates a large, legal, local test library for performance measurement
/// (`--fixture-library <count>`). Content is synthetic bytes created on this Mac; nothing is
/// downloaded. Runs once per state directory.
enum QAFixtures {
    static let names = ["Field Recordings", "Public Domain Scans", "Open Dataset", "Creative Commons Audio",
                        "Sample Footage", "Documentation Bundle", "Research Archive", "Photo Collection"]

    /// A small deterministic folder for exercising torrent creation in UI tests.
    static func creatorSample(in directory: URL) throws -> URL {
        let folder = directory.appendingPathComponent("QA Creator Sample", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data((0..<200_000).map { UInt8($0 % 253) }).write(to: folder.appendingPathComponent("a.bin"))
        try Data(repeating: 9, count: 50_000).write(to: folder.appendingPathComponent("notes.txt"))
        return folder
    }

    @MainActor
    static func populateLibrary(_ app: AppModel, count: Int) async {
        let marker = app.environment.stateDirectory.appendingPathComponent(".fixture-library-\(count)")
        let ready = Logger(subsystem: "com.macloving.torrentia", category: "qa")
        guard !FileManager.default.fileExists(atPath: marker.path) else {
            // Already built by an earlier run; measure_performance.sh still waits for this line.
            ready.notice("fixture library ready: \(count, privacy: .public) torrents")
            return
        }
        let content = app.environment.stateDirectory.appendingPathComponent("QAFixtureContent", isDirectory: true)
        let missing = app.environment.stateDirectory.appendingPathComponent("QAFixtureMissing", isDirectory: true)
        try? FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: missing, withIntermediateDirectories: true)
        let labels = app.settings.labels.map(\.id)

        for i in 0..<count {
            let name = String(format: "%@ %04d.bin", names[i % names.count], i + 1)
            let file = content.appendingPathComponent(name)
            let size = 16_384 * (1 + (i * 7919) % 12)
            var bytes = [UInt8](repeating: 0, count: size)
            var x = UInt32(truncatingIfNeeded: i &* 2654435761) | 1
            for j in 0..<size { x ^= x << 13; x ^= x >> 17; x ^= x << 5; bytes[j] = UInt8(truncatingIfNeeded: x) }
            try? Data(bytes).write(to: file)
            var request = TorrentCreationRequest(sourcePath: file.path)
            request.version = .v1
            request.pieceSize = 16_384
            request.includeCreationDate = false
            guard let torrent = try? await TorrentCreator.create(request, progress: { _ in }) else { continue }
            // Two-thirds have their data (seeding-ready), one third don't (0%, paused).
            var options = AddTorrentOptions(savePath: (i % 3 == 2 ? missing : content).path)
            options.startMode = .paused
            if let id = try? await app.engine.add(.torrentFile(torrent.torrentData), options: options), !labels.isEmpty, i % 4 == 0 {
                app.updateMetadata([id]) { $0.labelIDs = [labels[i % labels.count]] }
            }
        }
        FileManager.default.createFile(atPath: marker.path, contents: Data())
        app.store.replaceAll(await app.engine.allSnapshots())
        ready.notice("fixture library ready: \(count, privacy: .public) torrents")
    }
}
