import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Magnet link parsing")
struct MagnetLinkTests {
    private let v1 = Sample.v1
    private let v2 = Sample.v2

    // MARK: Info hashes

    @Test("Hex v1 hash is accepted and lowercased")
    func hexV1() throws {
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(v1.uppercased())")
        #expect(magnet.infoHashes.v1 == v1)
        #expect(magnet.infoHashes.v2 == nil)
        #expect(magnet.infoHashes.protocolVersion == .v1)
        #expect(magnet.id == TorrentID(v1))
    }

    @Test("Base32 v1 hash decodes to the same hex hash")
    func base32V1() throws {
        let upper = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(Sample.v1Base32)")
        let lower = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(Sample.v1Base32.lowercased())")
        #expect(upper.infoHashes.v1 == v1)
        #expect(lower.infoHashes.v1 == v1)
    }

    @Test("btmh v2 hash requires the 1220 multihash prefix")
    func v2Multihash() throws {
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btmh:1220\(v2)")
        #expect(magnet.infoHashes.v2 == v2)
        #expect(magnet.infoHashes.v1 == nil)
        #expect(magnet.infoHashes.protocolVersion == .v2)
        #expect(magnet.id?.rawValue == v2)

        #expect(throws: MagnetLink.ParseError.invalidInfoHash("1320\(v2)")) {
            try MagnetLink(parsing: "magnet:?xt=urn:btmh:1320\(v2)")
        }
        #expect(throws: MagnetLink.ParseError.self) {
            try MagnetLink(parsing: "magnet:?xt=urn:btmh:\(v2)")          // no prefix
        }
        #expect(throws: MagnetLink.ParseError.self) {
            try MagnetLink(parsing: "magnet:?xt=urn:btmh:1220\(v2.dropLast())")  // 63 digits
        }
    }

    @Test("Hybrid magnet carries both hashes and is identified by v1")
    func hybrid() throws {
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(v1)&xt=urn:btmh:1220\(v2)")
        #expect(magnet.infoHashes == InfoHashes(v1: v1, v2: v2))
        #expect(magnet.infoHashes.protocolVersion == .hybrid)
        #expect(magnet.id?.rawValue == v1)
    }

    @Test("Numbered parameters (xt.1, tr.2) are honoured")
    func numberedParameters() throws {
        let magnet = try MagnetLink(parsing:
            "magnet:?xt.1=urn:btih:\(v1)&xt.2=urn:btmh:1220\(v2)&tr.1=udp://a.example:80&tr.2=https://b.example/announce")
        #expect(magnet.infoHashes.protocolVersion == .hybrid)
        #expect(magnet.trackers == ["udp://a.example:80", "https://b.example/announce"])
    }

    @Test("Scheme and parameter names are case-insensitive")
    func caseInsensitivePrefix() throws {
        let magnet = try MagnetLink(parsing: "  MAGNET:?XT=URN:BTIH:\(v1.uppercased())&DN=Name\n")
        #expect(magnet.infoHashes.v1 == v1)
        #expect(magnet.displayName == "Name")
        #expect(magnet.uri.hasPrefix("MAGNET:?"))
        #expect(!magnet.uri.hasSuffix("\n"))
    }

    @Test("Unknown exact topics are ignored")
    func unknownTopic() {
        #expect(throws: MagnetLink.ParseError.missingInfoHash) {
            try MagnetLink(parsing: "magnet:?xt=urn:sha1:ABCDEF&dn=x")
        }
    }

    // MARK: Display name

    @Test("Display name decodes + and %20 as spaces, %2B as a literal plus",
          arguments: [
              ("Hello+World", "Hello World"),
              ("Hello%20World", "Hello World"),
              ("C%2B%2B+Primer", "C++ Primer"),
              ("Caf%C3%A9", "Café"),
              ("+padded+", "padded"),
          ])
    func displayName(raw: String, expected: String) throws {
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(v1)&dn=\(raw)")
        #expect(magnet.displayName == expected)
    }

    @Test("Blank display names become nil", arguments: ["", "%20%20", "+++"])
    func blankDisplayName(raw: String) throws {
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(v1)&dn=\(raw)")
        #expect(magnet.displayName == nil)
    }

    // MARK: Trackers, web seeds, peers

    @Test("Accepted tracker schemes", arguments: [
        "http://tracker.example/announce",
        "https://tracker.example/announce",
        "udp://tracker.example:1337/announce",
        "wss://tracker.example/ws",
        "https%3A%2F%2Fencoded.example%2Fannounce",
    ])
    func acceptedTrackers(tracker: String) throws {
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(v1)&tr=\(tracker)")
        #expect(magnet.trackers.count == 1)
        #expect(magnet.trackers.first == tracker.removingPercentEncoding)
    }

    @Test("Rejected tracker values", arguments: [
        "javascript:alert(1)",
        "file:///etc/passwd",
        "http://",
        "udp:///announce",
        "ftp://tracker.example/announce",
        "tracker.example/announce",
        "data:text/html,hi",
    ])
    func rejectedTrackers(tracker: String) throws {
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(v1)&tr=\(tracker)")
        #expect(magnet.trackers.isEmpty)
    }

    @Test("Duplicate trackers are removed, order preserved")
    func duplicateTrackers() throws {
        let magnet = try MagnetLink(parsing:
            "magnet:?xt=urn:btih:\(v1)&tr=udp://b.example:1&tr=udp://a.example:1&tr=udp://b.example:1&tr=udp%3A%2F%2Fa.example%3A1")
        #expect(magnet.trackers == ["udp://b.example:1", "udp://a.example:1"])
    }

    @Test("Web seeds must be http(s); x.pe peers are kept")
    func webSeedsAndPeers() throws {
        let magnet = try MagnetLink(parsing:
            "magnet:?xt=urn:btih:\(v1)&ws=https://seed.example/file&ws=ftp://seed.example/file&ws=http://seed2.example/f&x.pe=10.0.0.1:6881")
        #expect(magnet.webSeeds == ["https://seed.example/file", "http://seed2.example/f"])
        #expect(magnet.peers == ["10.0.0.1:6881"])
    }

    @Test("Malformed pairs and unknown keys are ignored")
    func ignoresNoise() throws {
        let magnet = try MagnetLink(parsing: "magnet:?&&xt=urn:btih:\(v1)&novalue&kt=keyword&as=https://x.example/a.torrent&")
        #expect(magnet.infoHashes.v1 == v1)
        #expect(magnet.trackers.isEmpty)
        #expect(magnet.selectedFileIndices == nil)
    }

    // MARK: File selection

    @Test("so= selects files and ranges", arguments: [
        ("0", [0]),
        ("0,2,4-6", [0, 2, 4, 5, 6]),
        ("3-3", [3]),
        ("1,5-3,7", [1, 7]),          // reversed range skipped
        ("0-99999", Array(0...99_999)),
    ])
    func selection(value: String, expected: [Int]) throws {
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(v1)&so=\(value)")
        #expect(magnet.selectedFileIndices == expected)
    }

    @Test("Unusable so= values give no selection", arguments: ["abc", "5-3", "0-100000", "", "1-2-3"])
    func invalidSelection(value: String) throws {
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(v1)&so=\(value)")
        #expect(magnet.selectedFileIndices == nil)
    }

    // MARK: Errors

    @Test("Inputs that aren't magnets", arguments: [
        "", "http://example.com/a.torrent", "magnet:", "magnet:xt=urn:btih:abc", "xt=urn:btih:\(Sample.v1)",
    ])
    func notAMagnet(input: String) {
        #expect(throws: MagnetLink.ParseError.notAMagnet) { try MagnetLink(parsing: input) }
    }

    @Test("Magnets without a BitTorrent hash")
    func missingHash() {
        #expect(throws: MagnetLink.ParseError.missingInfoHash) { try MagnetLink(parsing: "magnet:?") }
        #expect(throws: MagnetLink.ParseError.missingInfoHash) { try MagnetLink(parsing: "magnet:?dn=Name&tr=udp://a.example:1") }
    }

    @Test("Malformed v1 hashes", arguments: [
        "xyz",
        String(repeating: "g", count: 40),
        String(Sample.v1.dropLast()),
        Sample.v1 + "0",
        "YEX6DQDLXISUVHOJ6UM3GNNKPQJWPKE1",   // '1' is not base32
        "YEX6DQDLXISUVHOJ6UM3GNNKPQJWPKE",    // 31 characters
    ])
    func invalidHash(hash: String) {
        #expect(throws: MagnetLink.ParseError.invalidInfoHash(hash)) {
            try MagnetLink(parsing: "magnet:?xt=urn:btih:\(hash)")
        }
    }

    @Test("An all-zero hash identifies nothing and is rejected")
    func zeroHash() {
        #expect(throws: MagnetLink.ParseError.self) {
            try MagnetLink(parsing: "magnet:?xt=urn:btih:\(String(repeating: "0", count: 40))")
        }
        #expect(throws: MagnetLink.ParseError.self) {
            try MagnetLink(parsing: "magnet:?xt=urn:btmh:1220\(String(repeating: "0", count: 64))")
        }
    }

    @Test("A zero v1 alongside a real v2 keeps the v2 hash")
    func zeroV1WithV2() throws {
        let magnet = try MagnetLink(parsing: "magnet:?xt=urn:btih:\(String(repeating: "0", count: 40))&xt=urn:btmh:1220\(v2)")
        #expect(magnet.infoHashes.v1 == nil)
        #expect(magnet.infoHashes.v2 == v2)
    }

    @Test("Length limit is 64 KiB of UTF-8, measured after trimming")
    func lengthLimit() throws {
        let base = "magnet:?xt=urn:btih:\(v1)&x="
        let atLimit = base + String(repeating: "a", count: MagnetLink.maximumLength - base.utf8.count)
        #expect(atLimit.utf8.count == MagnetLink.maximumLength)
        _ = try MagnetLink(parsing: "   " + atLimit + "\n")
        #expect(throws: MagnetLink.ParseError.tooLong) { try MagnetLink(parsing: atLimit + "a") }
        // Multibyte characters count by bytes, and the check runs before the scheme check.
        #expect(throws: MagnetLink.ParseError.tooLong) {
            try MagnetLink(parsing: String(repeating: "é", count: MagnetLink.maximumLength / 2 + 1))
        }
    }

    @Test("Every error has a user-facing description")
    func errorDescriptions() {
        let errors: [MagnetLink.ParseError] = [.notAMagnet, .missingInfoHash, .invalidInfoHash("x"), .tooLong]
        for error in errors {
            #expect(error.errorDescription?.isEmpty == false)
        }
    }

    // MARK: Building

    @Test("make() round-trips hashes, name and trackers")
    func makeRoundTrip() throws {
        let hashes = InfoHashes(v1: v1, v2: v2)
        let name = "My File & Co / 1+1 = 2?"
        let trackers = ["udp://t.example:80/announce", "https://t2.example/announce?passkey=x&y=z"]
        let uri = MagnetLink.make(infoHashes: hashes, name: name, trackers: trackers)
        #expect(uri.hasPrefix("magnet:?xt=urn:btih:\(v1)&xt=urn:btmh:1220\(v2)"))
        #expect(!uri.contains(" "))

        let parsed = try MagnetLink(parsing: uri)
        #expect(parsed.infoHashes == hashes)
        #expect(parsed.displayName == name)
        #expect(parsed.trackers == trackers)
    }

    @Test("make() omits empty names and absent hashes")
    func makeMinimal() {
        #expect(MagnetLink.make(infoHashes: InfoHashes(v1: v1, v2: nil), name: "", trackers: [])
                == "magnet:?xt=urn:btih:\(v1)")
        #expect(MagnetLink.make(infoHashes: InfoHashes(v1: nil, v2: v2), name: nil, trackers: [])
                == "magnet:?xt=urn:btmh:1220\(v2)")
    }
}

@Suite("Torrent input classification")
struct TorrentInputTests {
    @Test("Magnets are recognised")
    func magnet() {
        guard case .magnet(let m)? = TorrentInput.classify("  magnet:?xt=urn:btih:\(Sample.v1)  ") else {
            Issue.record("expected a magnet"); return
        }
        #expect(m.infoHashes.v1 == Sample.v1)
    }

    @Test("http(s) URLs with a host are remote torrents", arguments: [
        "https://example.com/file.torrent", "http://example.com/download?id=5", "HTTPS://EXAMPLE.COM/x",
    ])
    func remote(text: String) {
        #expect(TorrentInput.classify(text) == .remoteTorrent(URL(string: text)!))
    }

    @Test("Local .torrent file URLs are accepted, other files are not")
    func localFiles() {
        let url = URL(string: "file:///Users/test/Downloads/Linux.TORRENT")!
        #expect(TorrentInput.classify(url.absoluteString) == .localFile(url))
        #expect(TorrentInput.classify("file:///Users/test/Downloads/notes.txt") == nil)
    }

    @Test("Garbage is rejected", arguments: [
        "", "garbage", "https://", "ftp://example.com/a.torrent", "javascript:alert(1)",
        "magnet:?dn=no-hash", "/Users/test/a.torrent",
    ])
    func garbage(text: String) {
        #expect(TorrentInput.classify(text) == nil)
    }

    @Test("extractAll finds every link once, in order")
    func extractAll() throws {
        let magnet = "magnet:?xt=urn:btih:\(Sample.v1)&dn=One"
        let text = """
        Here are some links: \(magnet)
        <a href="https://example.com/a.torrent">download</a>
        duplicate \(magnet) and "https://example.com/b.torrent"
        file:///tmp/c.torrent garbage ftp://nope.example/x
        """
        let inputs = TorrentInput.extractAll(from: text)
        #expect(inputs.count == 4)
        #expect(inputs[0] == .magnet(try MagnetLink(parsing: magnet)))
        #expect(inputs[1] == .remoteTorrent(URL(string: "https://example.com/a.torrent")!))
        #expect(inputs[2] == .remoteTorrent(URL(string: "https://example.com/b.torrent")!))
        #expect(inputs[3] == .localFile(URL(string: "file:///tmp/c.torrent")!))
    }

    @Test("extractAll on text without links is empty")
    func extractNothing() {
        #expect(TorrentInput.extractAll(from: "nothing to see here\n\n  ").isEmpty)
    }
}
