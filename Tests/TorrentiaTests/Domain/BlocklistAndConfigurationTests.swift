import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Blocklist parsing")
struct BlocklistParserTests {
    private func range(_ line: String) -> IPRange? { BlocklistParser.parse(line: line) }

    @Test("P2P plaintext lines")
    func p2p() throws {
        let r = try #require(range("Some Org:1.2.3.0-1.2.3.255"))
        #expect(r.start == [1, 2, 3, 0])
        #expect(r.end == [1, 2, 3, 255])
        #expect(!r.isIPv6)
        // Descriptions may contain colons, commas and spaces around the dash.
        #expect(range("Evil: Corp: HQ:10.0.0.1 - 10.0.0.5")?.end == [10, 0, 0, 5])
        #expect(range("Foo, Inc:1.2.3.0-1.2.3.255")?.start == [1, 2, 3, 0])
    }

    @Test("eMule DAT lines honour the access level")
    func dat() throws {
        let r = try #require(range("001.002.003.000 - 001.002.003.255 , 000 , Some description"))
        #expect(r.start == [1, 2, 3, 0])
        #expect(r.end == [1, 2, 3, 255])
        #expect(range("001.002.003.000 - 001.002.003.255 , 127 , blocked") != nil)
        #expect(range("001.002.003.000 - 001.002.003.255 , 128 , allowed") == nil)
        #expect(range("001.002.003.000 - 001.002.003.255 , 255 , allowed") == nil)
    }

    @Test("CIDR blocks expand to their range")
    func cidr() throws {
        let eight = try #require(range("10.0.0.0/8"))
        #expect(eight.start == [10, 0, 0, 0])
        #expect(eight.end == [10, 255, 255, 255])
        let host = try #require(range("192.168.1.77/24"))
        #expect(host.start == [192, 168, 1, 0])      // host bits are cleared
        #expect(host.end == [192, 168, 1, 255])
        #expect(range("8.8.8.8/32")?.start == range("8.8.8.8/32")?.end)
        #expect(range("0.0.0.0/0")?.end == [255, 255, 255, 255])
        #expect(range("1.2.3.4/33") == nil)
        #expect(range("1.2.3.4/-1") == nil)
        #expect(range("1.2.3.4/abc") == nil)
    }

    @Test("IPv6 CIDR and single addresses")
    func ipv6() throws {
        let block = try #require(range("2001:db8::/32"))
        #expect(block.isIPv6)
        #expect(block.start == [0x20, 0x01, 0x0d, 0xb8] + Array(repeating: 0, count: 12))
        #expect(block.end == [0x20, 0x01, 0x0d, 0xb8] + Array(repeating: 0xff, count: 12))
        let loopback = try #require(range("::1"))
        #expect(loopback.start == Array(repeating: 0, count: 15) + [1])
        #expect(loopback.start == loopback.end)
        #expect(range("2001:db8::1-2001:db8::ff")?.end.last == 0xff)
        #expect(range("::/129") == nil)
        #expect(range("2001:db8:::1") == nil)
    }

    @Test("Single IPv4 addresses and zero-padded octets")
    func singles() {
        #expect(range("8.8.8.8")?.start == [8, 8, 8, 8])
        #expect(range("8.8.8.8")?.end == [8, 8, 8, 8])
        #expect(range("010.001.000.001")?.start == [10, 1, 0, 1])
        #expect(range("  4.4.4.4  ")?.start == [4, 4, 4, 4])
    }

    @Test("Malformed lines", arguments: [
        "256.1.1.1", "1.2.3", "1.2.3.4.5", "a.b.c.d", "1.2.3.4-1.2.3.3", "1.2.3.4-::1", "1.2.3.0001",
        "1.2.3.-4", "hello world", "1.2.3.4-", "\u{0661}.\u{0662}.\u{0663}.\u{0664}", "",
    ])
    func malformed(line: String) {
        #expect(range(line) == nil)
    }

    @Test("IPRange validates family and order")
    func ipRangeValidation() {
        #expect(IPRange(start: [1, 2, 3, 4], end: [1, 2, 3, 4]) != nil)
        #expect(IPRange(start: [1, 2, 3, 5], end: [1, 2, 3, 4]) == nil)
        #expect(IPRange(start: [1, 2, 3, 4], end: Array(repeating: 0xff, count: 16)) == nil)
        #expect(IPRange(start: [1, 2, 3, 4, 5], end: [1, 2, 3, 4, 6]) == nil)
        #expect(IPRange(start: [], end: []) == nil)
    }

    @Test("Consuming a file skips comments and counts malformed lines")
    func consume() {
        var parser = BlocklistParser()
        let text = """
        # comment
        // another comment

        Org:1.2.3.0-1.2.3.255
        10.0.0.0/8
        garbage line
        001.002.003.000 - 001.002.003.255 , 200 , allowed
        ::1
        """
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) { parser.consume(line: line) }
        #expect(parser.ranges.count == 3)
        #expect(parser.parsedLines == 5)
        #expect(parser.malformedLines == 2)      // the garbage line and the allowed DAT entry
        #expect(!parser.isFull)
    }

    @Test("Parsing stops adding ranges at the maximum")
    func maximum() {
        var parser = BlocklistParser(maximumRanges: 2)
        for line in ["1.1.1.1", "2.2.2.2", "3.3.3.3", "junk"] { parser.consume(line: Substring(line)) }
        #expect(parser.ranges.count == 2)
        #expect(parser.isFull)
        #expect(parser.parsedLines == 4)
        #expect(parser.malformedLines == 0)
        #expect(parser.ranges.last?.start == [2, 2, 2, 2])
    }

    @Test("Packing uses 8 bytes per IPv4 range and 32 per IPv6 range")
    func pack() throws {
        let ranges = try [range("1.2.3.4"), range("10.0.0.0/8"), range("2001:db8::/32")].map { try #require($0) }
        let packed = BlocklistParser.pack(ranges)
        #expect(packed.v4.count == 16)
        #expect(packed.v6.count == 32)
        #expect(Array(packed.v4) == [1, 2, 3, 4, 1, 2, 3, 4, 10, 0, 0, 0, 10, 255, 255, 255])
        #expect(Array(packed.v6.prefix(4)) == [0x20, 0x01, 0x0d, 0xb8])
        #expect(BlocklistParser.pack([]).v4.isEmpty)
    }
}

@Suite("Engine configuration")
struct EngineConfigurationTests {
    @Test("Defaults are valid")
    func defaults() {
        let config = EngineConfiguration()
        #expect(config.validationProblems().isEmpty)
        #expect(!config.enableLSD && !config.enableUPnP && !config.enableNATPMP)   // local-network features are opt-in
        #expect(config.encryption == .preferred)
    }

    @Test("Listen port range", arguments: [(0, true), (1_024, true), (51_413, true), (65_535, true), (80, false), (1_023, false), (65_536, false), (-1, false)])
    func listenPort(port: Int, valid: Bool) {
        var config = EngineConfiguration()
        config.listenPort = port
        #expect(config.validationProblems().isEmpty == valid)
    }

    @Test("Each invalid setting produces one problem")
    func individualProblems() {
        let mutations: [(inout EngineConfiguration) -> Void] = [
            { $0.enableTCP = false; $0.enableUTP = false },
            { $0.enableIPv4 = false; $0.enableIPv6 = false },
            { $0.proxy.kind = .socks5; $0.proxy.host = "   " },
            { $0.proxy.kind = .http; $0.proxy.host = "proxy.example"; $0.proxy.port = 0 },
            { $0.vpnOnlyMode = true; $0.bindInterface = nil },
            { $0.vpnOnlyMode = true; $0.bindInterface = "" },
            { $0.uploadLimit = -1 },
            { $0.alternativeDownloadLimit = -5 },
            { $0.maxActiveDownloads = 0 },
            { $0.maxActiveTorrents = 0 },
        ]
        for mutate in mutations {
            var config = EngineConfiguration()
            mutate(&config)
            #expect(config.validationProblems().count == 1)
        }
    }

    @Test("Problems accumulate")
    func accumulate() {
        var config = EngineConfiguration()
        config.listenPort = 22
        config.enableTCP = false; config.enableUTP = false
        config.downloadLimit = -1
        #expect(config.validationProblems().count == 3)
    }

    @Test("Valid proxy and VPN settings pass")
    func validAdvanced() {
        var config = EngineConfiguration()
        config.proxy.kind = .socks5; config.proxy.host = "127.0.0.1"; config.proxy.port = 9050
        config.vpnOnlyMode = true; config.bindInterface = "utun4"
        #expect(config.validationProblems().isEmpty)
        #expect(ProxyConfiguration().isValid)
    }

    @Test("Alternative speeds switch the effective limits")
    func effectiveLimits() {
        var config = EngineConfiguration()
        config.downloadLimit = 100; config.uploadLimit = 50
        #expect(config.effectiveDownloadLimit == 100 && config.effectiveUploadLimit == 50)
        config.alternativeSpeedsEnabled = true
        #expect(config.effectiveDownloadLimit == config.alternativeDownloadLimit)
        #expect(config.effectiveUploadLimit == config.alternativeUploadLimit)
    }

    @Test("Random ports stay in the dynamic range")
    func randomPort() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<1_000 {
            #expect((49_152...65_000).contains(EngineConfiguration.randomPort(using: &generator)))
        }
    }

    @Test("Configuration round-trips through Codable")
    func codable() throws {
        var config = EngineConfiguration()
        config.listenPort = 51_413; config.proxy.kind = .socks4; config.defaultTrackers = ["udp://t.example:1"]
        #expect(try JSONDecoder().decode(EngineConfiguration.self, from: JSONEncoder().encode(config)) == config)
        for policy in EncryptionPolicy.allCases { #expect(!policy.title.isEmpty) }
        for kind in ProxyKind.allCases { #expect(!kind.title.isEmpty) }
        for backend in DiskBackend.allCases { #expect(!backend.title.isEmpty) }
    }
}
