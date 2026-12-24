import Foundation
import Testing
@testable import TorrentiaDomain

/// Files and links that anyone can send, built to crash or exhaust whatever reads them.
@Suite("Hostile torrents and magnet links")
struct HostileInputTests {
    @Test("Quick Look: absurd string lengths are malformed, not a crash", arguments: [
        "9223372036854775807:x", "d4:info9223372036854775807:e", "d9223372036854775806:", "l9223372036854775800:abce",
    ])
    func stringLengthOverflow(_ text: String) {
        #expect(throws: TorrentFileSummary.ParseError.self) { try TorrentFileSummary.parse(Data(text.utf8)) }
    }

    @Test("Quick Look: file sizes that overflow when added are capped")
    func sizeOverflow() throws {
        let file = "d6:lengthi9223372036854775807e4:pathl1:aee"
        let summary = try TorrentFileSummary.parse(Data("d4:infod5:filesl\(file)\(file)e4:name1:nee".utf8))
        #expect(summary.files.count == 2)
        #expect(summary.totalSize == .max)
    }

    @Test("Quick Look: a file of millions of tiny values is refused")
    func valueBomb() {
        let bomb = Data("d1:al".utf8) + Data(repeating: UInt8(ascii: "l"), count: 1) + Data(String(repeating: "le", count: 5_000_000).utf8) + Data("eee".utf8)
        #expect(throws: TorrentFileSummary.ParseError.self) { try TorrentFileSummary.parse(bomb) }
    }

    @Test("Quick Look: a hundred thousand trackers don't stall the preview")
    func manyTrackers() throws {
        let tiers = (0..<100_000).map { "l6:\(String(format: "%06d", $0))e" }.joined()
        var count = 0
        let elapsed = try ContinuousClock().measure {
            count = try TorrentFileSummary.parse(Data("d13:announce-listl\(tiers)e4:infod4:name1:nee".utf8)).trackers.count
        }
        #expect(count > 0 && count <= TorrentFileSummary.maximumTrackers)
        #expect(elapsed < .seconds(8))
    }

    @Test("A short magnet link can't ask for billions of file numbers")
    func magnetSelectionBomb() throws {
        let so = Array(repeating: "0-99999", count: 7_000).joined(separator: ",")
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(Sample.v1)&so=\(so)")
        #expect(magnet.selectedFileIndices?.count == MagnetLink.maximumSelection)
        #expect(try MagnetLink(parsing: "magnet:?xt=urn:btih:\(Sample.v1)&so=1,3-5").selectedFileIndices == [1, 3, 4, 5])
    }
}
