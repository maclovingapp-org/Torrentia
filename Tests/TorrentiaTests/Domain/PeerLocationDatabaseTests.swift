import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Offline peer locations")
struct PeerLocationDatabaseTests {
    /// A tiny database in the bundled format: DE and US, three IPv4 ranges, two IPv6 ranges.
    static func sample() -> Data {
        var data = Data("TGEO".utf8)
        data.append(1); data.append(contentsOf: [0, 0, 0])
        func le<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        le(UInt32(20261101))
        le(UInt16(2))
        data.append(contentsOf: Array("DE".utf8)); le(Int16(5100)); le(Int16(1000))
        data.append(contentsOf: Array("US".utf8)); le(Int16(3900)); le(Int16(-9800))
        le(UInt32(3))
        le(UInt32(0)); le(UInt32(0x0100_0000)); le(UInt32(0x0200_0000))      // 0.0.0.0, 1.0.0.0, 2.0.0.0
        le(UInt16(0xFFFF)); le(UInt16(0)); le(UInt16(1))
        le(UInt32(2))
        le(UInt64(0)); le(UInt64(0x2001_0DB8_0000_0000))
        le(UInt16(0xFFFF)); le(UInt16(1))
        return data
    }

    @Test("Reads the header, countries and data date")
    func header() throws {
        let db = try #require(PeerLocationDatabase(data: Self.sample()))
        #expect(db.dataDate == 20261101)
        #expect(db.countries.map(\.code) == ["DE", "US"])
        #expect(db.countries[0].latitude == 51 && db.countries[0].longitude == 10)
    }

    @Test("IPv4 endpoints land in the range that contains them")
    func ipv4() throws {
        let db = try #require(PeerLocationDatabase(data: Self.sample()))
        #expect(db.country(for: "1.2.3.4:6881")?.code == "DE")
        #expect(db.country(for: "1.255.255.255")?.code == "DE")
        #expect(db.country(for: "2.0.0.0")?.code == "US")
        #expect(db.country(for: "203.0.113.9:51413")?.code == "US")
        #expect(db.country(for: "0.0.0.1") == nil)        // a "no country" range
    }

    @Test("IPv6 uses the top 64 bits; IPv4-mapped addresses count as IPv4")
    func ipv6() throws {
        let db = try #require(PeerLocationDatabase(data: Self.sample()))
        #expect(db.country(for: "[2001:db8::1]:51413")?.code == "US")
        #expect(db.country(for: "2001:db8:ffff::1")?.code == "US")
        #expect(db.country(for: "[::1]:6881") == nil)
        #expect(db.country(for: "::ffff:1.2.3.4")?.code == "DE")
        #expect(db.country(for: "[fe80::1%en0]:6881")?.code == "US")   // zone dropped, falls in the last range
    }

    @Test("Anything that isn't an address, and damaged data, give nothing")
    func invalid() throws {
        let db = try #require(PeerLocationDatabase(data: Self.sample()))
        #expect(db.country(for: "") == nil)
        #expect(db.country(for: "not an address") == nil)
        #expect(db.country(for: "999.1.1.1:80") == nil)
        #expect(PeerLocationDatabase(data: Self.sample().prefix(30)) == nil)
        #expect(PeerLocationDatabase(data: Data("NOPE".utf8)) == nil)
    }

    /// The bundled database itself: well-known public resolvers land where they're registered.
    @Test("The bundled PeerCountries.bin loads and places known addresses")
    func bundledFile() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/PeerCountries.bin"))
        let db = try #require(PeerLocationDatabase(data: data))
        #expect(db.countries.count > 200)
        #expect(db.dataDate >= 20260101)
        #expect(db.country(for: "8.8.8.8:53")?.code == "US")
        #expect(db.country(for: "[2001:4860:4860::8888]:53") != nil)   // anycast; DB-IP lists it as CA
        #expect(db.country(for: "192.168.1.20:6881") == nil)
        #expect(db.country(for: "10.0.0.1") == nil)
    }
}
