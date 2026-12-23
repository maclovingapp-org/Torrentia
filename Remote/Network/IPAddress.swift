import Foundation
import Network

/// A numeric IPv4 or IPv6 address, used for allowlist decisions.
///
/// IPv4-mapped IPv6 addresses (`::ffff:a.b.c.d`) are normalised to IPv4 so a dual-stack
/// listener cannot be used to sidestep an IPv4 rule.
struct IPAddress: Sendable, Hashable, CustomStringConvertible {
    enum Family: Sendable, Hashable { case v4, v6 }

    let family: Family
    /// 4 bytes for IPv4, 16 bytes for IPv6, network byte order.
    let bytes: [UInt8]

    init?(bytes: [UInt8]) {
        switch bytes.count {
        case 4:
            family = .v4
            self.bytes = bytes
        case 16:
            if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
                family = .v4
                self.bytes = Array(bytes[12..<16])
            } else {
                family = .v6
                self.bytes = bytes
            }
        default:
            return nil
        }
    }

    /// Parses a numeric address. Zone identifiers ("fe80::1%en0") are ignored; brackets are
    /// accepted for IPv6. Host names are never resolved.
    init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
        guard !text.isEmpty, text.utf8.count <= 64 else { return nil }
        if text.contains(":") {
            var storage = in6_addr()
            guard inet_pton(AF_INET6, text, &storage) == 1 else { return nil }
            let raw = withUnsafeBytes(of: storage) { Array($0) }
            self.init(bytes: raw)
        } else {
            // inet_pton rejects the legacy shorthand forms ("127.1", octal) that inet_aton accepts.
            var storage = in_addr()
            guard inet_pton(AF_INET, text, &storage) == 1 else { return nil }
            let raw = withUnsafeBytes(of: storage) { Array($0) }
            self.init(bytes: raw)
        }
    }

    init?(_ host: NWEndpoint.Host) {
        switch host {
        case .ipv4(let address): self.init(bytes: Array(address.rawValue))
        case .ipv6(let address): self.init(bytes: Array(address.rawValue))
        case .name(let name, _): self.init(name)
        @unknown default: return nil
        }
    }

    var isLoopback: Bool {
        switch family {
        case .v4: bytes[0] == 127
        case .v6: bytes == [UInt8](repeating: 0, count: 15) + [1]
        }
    }

    var description: String {
        switch family {
        case .v4:
            return bytes.map(String.init).joined(separator: ".")
        case .v6:
            var storage = in6_addr()
            withUnsafeMutableBytes(of: &storage) { $0.copyBytes(from: bytes) }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &storage, &buffer, socklen_t(buffer.count)) != nil else { return "::" }
            return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    /// Form suitable for a URL authority or `Host` header.
    var hostLiteral: String { family == .v6 ? "[\(description)]" : description }
}

/// A CIDR block such as `192.168.1.0/24` or `fd00::/8`.
struct IPNetwork: Sendable, Hashable, CustomStringConvertible {
    let address: IPAddress
    let prefixLength: Int

    init?(_ string: String) {
        let parts = string.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2, let address = IPAddress(String(parts[0])) else { return nil }
        let maxLength = address.bytes.count * 8
        let length: Int
        if parts.count == 2 {
            guard parts[1].allSatisfy(\.isASCII), parts[1].allSatisfy(\.isNumber), parts[1].count <= 3,
                  var parsed = Int(parts[1]) else { return nil }
            // An IPv4-mapped IPv6 prefix is expressed in 128-bit terms; translate it.
            if address.family == .v4, String(parts[0]).contains(":") {
                guard parsed >= 96 else { return nil }
                parsed -= 96
            }
            guard (0...maxLength).contains(parsed) else { return nil }
            length = parsed
        } else {
            length = maxLength
        }
        self.init(address: address, prefixLength: length)
    }

    init(address: IPAddress, prefixLength: Int) {
        self.address = address
        self.prefixLength = prefixLength
    }

    func contains(_ candidate: IPAddress) -> Bool {
        guard candidate.family == address.family else { return false }
        var remaining = prefixLength
        for index in 0..<address.bytes.count where remaining > 0 {
            let bits = min(8, remaining)
            let mask: UInt8 = bits == 8 ? 0xFF : ~(0xFF >> UInt8(bits))
            if candidate.bytes[index] & mask != address.bytes[index] & mask { return false }
            remaining -= bits
        }
        return true
    }

    var description: String { "\(address)/\(prefixLength)" }

    /// True when every address in `self` is also in `other`.
    func isSubnet(of other: IPNetwork) -> Bool {
        prefixLength >= other.prefixLength && other.contains(address)
    }

    /// Whether an allowlist entry is so wide that it would admit the public internet.
    /// IPv6 private (fc00::/7) and link-local (fe80::/10) blocks are fine at any size.
    var isTooBroad: Bool {
        switch address.family {
        case .v4: return prefixLength < 8
        case .v6: return prefixLength < 16 && !Self.defaultPrivateNetworks.contains { $0.address.family == .v6 && isSubnet(of: $0) }
        }
    }

    /// Private and link-local ranges used when the user has not listed networks explicitly.
    /// Carrier-grade NAT (100.64.0.0/10) is deliberately absent: addresses there are shared
    /// with other customers of the ISP.
    static let defaultPrivateNetworks: [IPNetwork] = [
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "fc00::/7", "fe80::/10",
    ].compactMap(IPNetwork.init)
}

/// Decides which remote addresses may talk to the server at all.
struct RemoteAddressPolicy: Sendable, Equatable {
    var allowLAN: Bool
    var networks: [IPNetwork]

    init(allowLAN: Bool, allowedNetworks: [String]) {
        self.allowLAN = allowLAN
        let parsed = allowedNetworks.compactMap(IPNetwork.init)
        networks = parsed.isEmpty ? IPNetwork.defaultPrivateNetworks : parsed
    }

    func allows(_ address: IPAddress) -> Bool {
        if address.isLoopback { return true }
        guard allowLAN else { return false }
        return networks.contains { $0.contains(address) }
    }
}
