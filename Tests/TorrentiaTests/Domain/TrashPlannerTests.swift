import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Moving a torrent's data to the Trash")
struct TrashPlannerTests {
    private func make(_ tmp: TemporaryDirectory, _ files: [String]) throws {
        for file in files {
            let url = tmp.child(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
    }

    private func plan(_ tmp: TemporaryDirectory, _ files: [String], hashes: [String] = [], neighbours: [TrashPlanner.Neighbour] = []) -> [String] {
        let root = tmp.url.standardizedFileURL.path + "/"
        return TrashPlanner.targets(savePath: tmp.url.path, files: files, infoHashes: hashes, neighbours: neighbours)
            .map { $0.path.replacingOccurrences(of: root, with: "") }.sorted()
    }

    @Test("A folder that holds only the torrent goes whole, Finder clutter included")
    func wholeFolder() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        try make(tmp, ["Show/a.mkv", "Show/Subs/a.srt", "Show/.DS_Store", "Other/keep.txt"])
        #expect(plan(tmp, ["Show/a.mkv", "Show/Subs/a.srt", "Show/never-downloaded.nfo"]) == ["Show"])
    }

    @Test("Files the torrent didn't bring stay where they are")
    func unrelatedFiles() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        try make(tmp, ["Documents/taxes.pdf", "Documents/book.epub", "Documents/Extras/one.txt", "Documents/Extras/two.txt"])
        #expect(plan(tmp, ["Documents/book.epub", "Documents/Extras/one.txt", "Documents/Extras/two.txt"])
            == ["Documents/Extras", "Documents/book.epub"])
    }

    @Test("Another torrent's data is never included")
    func neighbours() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        try make(tmp, ["Pack/a.bin", "Pack/Inner/b.bin", "single.iso"])
        // The same top-level folder, whatever its case.
        #expect(plan(tmp, ["Pack/a.bin", "Pack/Inner/b.bin"], neighbours: [.init(savePath: tmp.url.path, topNames: ["pack"])]).isEmpty)
        // Another torrent saved inside this one's folder, using a file this torrent lists too.
        #expect(plan(tmp, ["Pack/a.bin", "Pack/Inner/b.bin"], neighbours: [.init(savePath: tmp.child("Pack/Inner").path, topNames: ["b.bin"])])
            == ["Pack/a.bin"])
        #expect(plan(tmp, ["single.iso"], neighbours: [.init(savePath: tmp.child("Pack").path, topNames: ["a.bin"])]) == ["single.iso"])
    }

    @Test("Links inside the folder are moved, never followed; paths can't climb out")
    func linksAndTraversal() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        try make(tmp, ["Elsewhere/precious.txt", "T/a.txt"])
        try FileManager.default.createSymbolicLink(at: tmp.child("T/link"), withDestinationURL: tmp.child("Elsewhere"))
        #expect(plan(tmp, ["T/a.txt", "T/link/precious.txt"]) == ["T/a.txt"])
        #expect(plan(tmp, ["../\(tmp.url.lastPathComponent)/T/a.txt"]).isEmpty)
    }

    @Test("The hidden file with pieces of skipped files goes too")
    func partsFile() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let hash = Sample.v1
        try make(tmp, ["a.bin", ".\(hash).parts"])
        #expect(plan(tmp, ["a.bin"], hashes: [hash]) == [".\(hash).parts", "a.bin"])
    }

    @Test("20,000 files are planned quickly")
    func large() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let files = (0..<20_000).map { "Big/d\($0 / 200)/f\($0).bin" }
        for d in 0..<100 { try FileManager.default.createDirectory(at: tmp.child("Big/d\(d)"), withIntermediateDirectories: true) }
        for f in files { FileManager.default.createFile(atPath: tmp.child(f).path, contents: nil) }
        let clock = ContinuousClock()
        var result: [String] = []
        let elapsed = clock.measure { result = plan(tmp, files) }
        #expect(result == ["Big"])
        #expect(elapsed < .seconds(10))
    }
}
