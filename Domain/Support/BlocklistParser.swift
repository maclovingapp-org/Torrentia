import Foundation

/// An inclusive IP range from a blocklist. Addresses are stored as big-endian bytes.
public struct IPRange: Sendable, Hashable {
    public var start: [UInt8]
    public var end: [UInt8]
    public var isIPv6: Bool { start.count == 16 }

    public init?(start: [UInt8], end: [UInt8]) {
        guard start.count == end.count, start.count == 4 || start.count == 16,
              start.lexicographicallyPrecedes(end) || start == end else { return nil }
        self.start = start; self.end = end
    }
}

/// Parses blocklists line by line. Supported formats:
/// * P2P plaintext: `Some description:1.2.3.0-1.2.3.255`
/// * eMule DAT: `001.002.003.000 - 001.002.003.255 , 000 , description` (access level < 128 blocks)
/// * CIDR: `10.0.0.0/8`, `2001:db8::/32`
/// * Single address per line
/// Comments (`#`, `//`) and blank lines are ignored; malformed lines are counted, not fatal.
public struct BlocklistParser: Sendable {
    public private(set) var ranges: [IPRange] = []
    public private(set) var malformedLines = 0
    public private(set) var parsedLines = 0
    public var maximumRanges: Int

    public init(maximumRanges: Int = 2_000_000) { self.maximumRanges = maximumRanges }

    public var isFull: Bool { ranges.count >= maximumRanges }

    public mutating func consume(line raw: Substring) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { return }
        parsedLines += 1
        guard !isFull else { return }
        if let range = Self.parse(line: line) {
            ranges.append(range)
        } else {
            malformedLines += 1
        }
    }

    public static func parse(line: String) -> IPRange? {
        // DAT format: "a - b , level , description"
        if line.contains(","), line.contains(" - ") || line.contains("-") {
            let fields = line.split(separator: ",", maxSplits: 2).map { $0.trimmingCharacters(in: .whitespaces) }
            if fields.count >= 2, let level = Int(fields[1]) {
                guard level < 128 else { return nil }
                return parseRange(fields[0])
            }
        }
        // P2P format: description is everything before the LAST colon that precedes an IPv4 range.
        if let match = line.range(of: #"(\d{1,3}(?:\.\d{1,3}){3})\s*-\s*(\d{1,3}(?:\.\d{1,3}){3})\s*$"#, options: .regularExpression) {
            return parseRange(String(line[match]))
        }
        return parseRange(line)
    }

    static func parseRange(_ text: String) -> IPRange? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let slash = t.firstIndex(of: "/") {
            guard let addr = parseAddress(String(t[..<slash])), let bits = Int(t[t.index(after: slash)...]),
                  bits >= 0, bits <= addr.count * 8 else { return nil }
            var start = addr, end = addr
            for bitIndex in bits..<(addr.count * 8) {
                let byte = bitIndex / 8, mask = UInt8(0x80 >> (bitIndex % 8))
                start[byte] &= ~mask
                end[byte] |= mask
            }
            return IPRange(start: start, end: end)
        }
        // Split "a-b" carefully so IPv6 addresses (which contain no '-') work.
        let parts = t.components(separatedBy: "-").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, let a = parseAddress(parts[0]), let b = parseAddress(parts[1]) {
            return IPRange(start: a, end: b)
        }
        if parts.count == 1, let a = parseAddress(parts[0]) { return IPRange(start: a, end: a) }
        return nil
    }

    /// Parses dotted IPv4 (allowing zero-padded octets like "001.002.003.004") or IPv6.
    public static func parseAddress(_ text: String) -> [UInt8]? {
        if text.contains(":") { return parseIPv6(text) }
        let octets = text.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for o in octets {
            guard !o.isEmpty, o.count <= 3, o.allSatisfy(\.isASCII), let v = Int(o), v <= 255 else { return nil }
            bytes.append(UInt8(v))
        }
        return bytes
    }

    static func parseIPv6(_ text: String) -> [UInt8]? {
        var addr = in6_addr()
        let ok = text.withCString { inet_pton(AF_INET6, $0, &addr) } == 1
        guard ok else { return nil }
        return withUnsafeBytes(of: addr) { Array($0) }
    }

    /// Packs ranges into the compact binary layout the engine bridge accepts:
    /// IPv4 as 8 bytes per range, IPv6 as 32 bytes per range.
    public static func pack(_ ranges: [IPRange]) -> (v4: Data, v6: Data) {
        var v4 = Data(), v6 = Data()
        v4.reserveCapacity(ranges.count * 8)
        for r in ranges {
            if r.isIPv6 { v6.append(contentsOf: r.start); v6.append(contentsOf: r.end) }
            else { v4.append(contentsOf: r.start); v4.append(contentsOf: r.end) }
        }
        return (v4, v6)
    }
}
