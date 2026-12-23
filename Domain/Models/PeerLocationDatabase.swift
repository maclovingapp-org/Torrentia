import Darwin
import Foundation

/// Maps a peer's IP address to its country, entirely offline, so the swarm globe can place peers
/// without sending any address anywhere.
///
/// The data is DB-IP Lite Country (CC BY 4.0) with country label points from Natural Earth
/// (public domain), packed by `script/tools/pack_peer_countries.py` into `PeerCountries.bin`:
/// little-endian, "TGEO" + version 1 + 3 reserved bytes + u32 data date (YYYYMMDD); u16 country
/// count, then per country 2 ASCII bytes, i16 lat×100, i16 lon×100; u32 IPv4 range count, the
/// u32 range starts, then a u16 country index each; u32 IPv6 range count, the u64 starts (top 64
/// bits of the address), then a u16 country index each. Index 0xFFFF means no country.
public struct PeerLocationDatabase: Sendable {
    public struct Country: Sendable, Hashable {
        /// ISO 3166-1 alpha-2, e.g. "DE".
        public let code: String
        public let latitude: Double
        public let longitude: Double
    }

    /// The month the data describes, as YYYYMMDD (the first of the month).
    public let dataDate: Int
    public let countries: [Country]
    private let v4Starts: [UInt32]
    private let v4Index: [UInt16]
    private let v6Starts: [UInt64]
    private let v6Index: [UInt16]

    public init?(data: Data) {
        var reader = Reader(data: data)
        guard reader.bytes(4) == Array("TGEO".utf8), reader.u8() == 1 else { return nil }
        _ = reader.bytes(3)
        guard let date = reader.u32(), let countryCount = reader.u16() else { return nil }
        var countries: [Country] = []
        countries.reserveCapacity(Int(countryCount))
        for _ in 0..<countryCount {
            guard let code = reader.bytes(2), let lat = reader.i16(), let lon = reader.i16(),
                  let text = String(bytes: code, encoding: .ascii) else { return nil }
            countries.append(Country(code: text, latitude: Double(lat) / 100, longitude: Double(lon) / 100))
        }
        guard let v4Count = reader.u32(), let v4Starts = reader.array(UInt32.self, count: Int(v4Count)),
              let v4Index = reader.array(UInt16.self, count: Int(v4Count)),
              let v6Count = reader.u32(), let v6Starts = reader.array(UInt64.self, count: Int(v6Count)),
              let v6Index = reader.array(UInt16.self, count: Int(v6Count)) else { return nil }
        dataDate = Int(date)
        self.countries = countries
        self.v4Starts = v4Starts; self.v4Index = v4Index
        self.v6Starts = v6Starts; self.v6Index = v6Index
    }

    /// The country for an address or a peer endpoint ("1.2.3.4:6881", "[2001:db8::1]:6881",
    /// a bare IPv4 or IPv6 address). Private, reserved and unknown addresses return nil.
    public func country(for endpoint: String) -> Country? {
        guard let address = Self.address(from: endpoint) else { return nil }
        switch address {
        case .v4(let value): return lookup(value, starts: v4Starts, index: v4Index)
        case .v6(let high): return lookup(high, starts: v6Starts, index: v6Index)
        }
    }

    private func lookup<T: Comparable>(_ value: T, starts: [T], index: [UInt16]) -> Country? {
        // The last range that starts at or before the value.
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= value { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let i = Int(index[low - 1])
        return i < countries.count ? countries[i] : nil
    }

    enum Address: Equatable {
        case v4(UInt32)
        case v6(UInt64)
    }

    /// Parses an address, dropping a port and IPv6 brackets. IPv4-mapped IPv6 counts as IPv4.
    static func address(from endpoint: String) -> Address? {
        var host = endpoint.trimmingCharacters(in: .whitespaces)
        if host.hasPrefix("["), let close = host.firstIndex(of: "]") {
            host = String(host[host.index(after: host.startIndex)..<close])
        } else if host.filter({ $0 == ":" }).count == 1, let colon = host.lastIndex(of: ":") {
            host = String(host[..<colon])
        }
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 { return .v4(UInt32(bigEndian: v4.s_addr)) }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, host, &v6) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: v6) { Array($0) }
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            return .v4(bytes[12..<16].reduce(0) { $0 << 8 | UInt32($1) })
        }
        return .v6(bytes[0..<8].reduce(0) { $0 << 8 | UInt64($1) })
    }

    private struct Reader {
        let data: Data
        var offset = 0

        mutating func bytes(_ count: Int) -> [UInt8]? {
            guard offset + count <= data.count else { return nil }
            defer { offset += count }
            return Array(data[data.startIndex + offset ..< data.startIndex + offset + count])
        }

        mutating func scalar<T: FixedWidthInteger>(_ type: T.Type) -> T? {
            let size = MemoryLayout<T>.size
            guard offset + size <= data.count else { return nil }
            defer { offset += size }
            return data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
        }

        mutating func u8() -> UInt8? { scalar(UInt8.self) }
        mutating func u16() -> UInt16? { scalar(UInt16.self) }
        mutating func u32() -> UInt32? { scalar(UInt32.self) }
        mutating func i16() -> Int16? { scalar(Int16.self) }

        mutating func array<T: FixedWidthInteger>(_ type: T.Type, count: Int) -> [T]? {
            let size = MemoryLayout<T>.size * count
            guard count >= 0, offset + size <= data.count else { return nil }
            defer { offset += size }
            return data.withUnsafeBytes { raw in
                (0..<count).map { T(littleEndian: raw.loadUnaligned(fromByteOffset: offset + $0 * MemoryLayout<T>.size, as: T.self)) }
            }
        }
    }
}
