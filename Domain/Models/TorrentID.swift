import Foundation

/// Stable identity for a torrent, derived from its info hash rather than a row position.
///
/// * v1 and hybrid torrents use the 40-character lowercase hex SHA-1 info hash.
/// * v2-only torrents use the 64-character lowercase hex SHA-256 info hash.
///
/// The identifier never changes for the life of a torrent, so it is safe to use as a
/// persistence key, a selection key, and a SwiftUI identity.
public struct TorrentID: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init?(_ string: String) {
        let lowered = string.lowercased()
        guard lowered.count == 40 || lowered.count == 64,
              lowered.allSatisfy({ $0.isHexDigit }) else { return nil }
        rawValue = lowered
    }

    /// Creates an identifier from a pair of info hashes, preferring v1 so that a hybrid
    /// torrent keeps the same identity whether it was added by v1 or v2 magnet.
    public init?(v1: String?, v2: String?) {
        if let v1, let id = TorrentID(v1), v1.count == 40, !InfoHashes.isZero(v1) {
            self = id
        } else if let v2, let id = TorrentID(v2), v2.count == 64, !InfoHashes.isZero(v2) {
            self = id
        } else {
            return nil
        }
    }

    public var description: String { rawValue }

    /// Abbreviated form for compact display ("a1b2c3d4…").
    public var short: String { String(rawValue.prefix(8)) }

    public static func < (lhs: TorrentID, rhs: TorrentID) -> Bool { lhs.rawValue < rhs.rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let id = TorrentID(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid torrent id")
        }
        self = id
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Both info hashes of a torrent. Hybrid torrents have both; v1-only or v2-only have one.
public struct InfoHashes: Hashable, Sendable, Codable {
    public var v1: String?
    public var v2: String?

    public init(v1: String?, v2: String?) {
        self.v1 = v1.flatMap { InfoHashes.isZero($0) || $0.isEmpty ? nil : $0.lowercased() }
        self.v2 = v2.flatMap { InfoHashes.isZero($0) || $0.isEmpty ? nil : $0.lowercased() }
    }

    public var id: TorrentID? { TorrentID(v1: v1, v2: v2) }

    public var protocolVersion: ProtocolVersion {
        switch (v1 != nil, v2 != nil) {
        case (true, true): .hybrid
        case (true, false): .v1
        case (false, true): .v2
        case (false, false): .unknown
        }
    }

    /// True when either hash of `self` matches either hash of `other`.
    public func overlaps(_ other: InfoHashes) -> Bool {
        if let a = v1, let b = other.v1, a == b { return true }
        if let a = v2, let b = other.v2, a == b { return true }
        return false
    }

    static func isZero(_ hex: String) -> Bool { hex.allSatisfy { $0 == "0" } }
}

public enum ProtocolVersion: String, Sendable, Codable, CaseIterable {
    case v1, v2, hybrid, unknown

    public var displayName: String {
        switch self {
        case .v1: String(localized: "BitTorrent v1")
        case .v2: String(localized: "BitTorrent v2")
        case .hybrid: String(localized: "Hybrid (v1 + v2)")
        case .unknown: String(localized: "Unknown until metadata arrives")
        }
    }
}
