import Foundation

/// A parsed and validated `magnet:` URI (BEP 9 / BEP 52).
///
/// Validation is deliberately strict: a magnet must carry at least one well-formed
/// `urn:btih:` (v1, 40 hex or 32 base32 characters) or `urn:btmh:` (v2 SHA-256 multihash)
/// exact topic. Trackers and web seeds must be http(s)/udp/wss URLs. Everything else is
/// preserved but ignored.
public struct MagnetLink: Sendable, Hashable {
    public var infoHashes: InfoHashes
    public var displayName: String?
    public var trackers: [String]
    public var webSeeds: [String]
    public var peers: [String]
    public var selectedFileIndices: [Int]?
    /// The normalised URI string that will be handed to the engine.
    public var uri: String

    public enum ParseError: Error, Sendable, Equatable, LocalizedError {
        case notAMagnet
        case missingInfoHash
        case invalidInfoHash(String)
        case tooLong

        public var errorDescription: String? {
            switch self {
            case .notAMagnet: String(localized: "This isn’t a magnet link. Magnet links start with “magnet:?”.")
            case .missingInfoHash: String(localized: "The magnet link doesn’t contain a BitTorrent info hash.")
            case .invalidInfoHash: String(localized: "The magnet link’s info hash is malformed.")
            case .tooLong: String(localized: "The magnet link is too long to be valid.")
            }
        }
    }

    public var id: TorrentID? { infoHashes.id }

    public static let maximumLength = 64 * 1024

    public init(parsing input: String) throws(ParseError) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= Self.maximumLength else { throw .tooLong }
        guard trimmed.lowercased().hasPrefix("magnet:?") else { throw .notAMagnet }

        let query = String(trimmed.dropFirst("magnet:?".count))
        var v1: String?
        var v2: String?
        var name: String?
        var trackers: [String] = []
        var seeds: [String] = []
        var peers: [String] = []
        var selection: [Int]?

        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            var key = String(parts[0]).lowercased()
            // Numbered parameters such as xt.1, tr.2 are allowed by the spec.
            if let dot = key.firstIndex(of: "."), key[key.index(after: dot)...].allSatisfy(\.isNumber) {
                key = String(key[..<dot])
            }
            let rawValue = String(parts[1]).replacingOccurrences(of: "+", with: " ")
            let value = rawValue.removingPercentEncoding ?? rawValue

            switch key {
            case "xt":
                let lower = value.lowercased()
                if lower.hasPrefix("urn:btih:") {
                    let hash = String(value.dropFirst("urn:btih:".count))
                    guard let hex = Self.normaliseV1(hash) else { throw .invalidInfoHash(hash) }
                    v1 = hex
                } else if lower.hasPrefix("urn:btmh:") {
                    let hash = String(lower.dropFirst("urn:btmh:".count))
                    // multihash: 0x12 (sha2-256) 0x20 (32 bytes) + 64 hex digits
                    guard hash.count == 68, hash.hasPrefix("1220"),
                          hash.dropFirst(4).allSatisfy(\.isHexDigit) else { throw .invalidInfoHash(hash) }
                    v2 = String(hash.dropFirst(4))
                }
            case "dn":
                name = value.trimmingCharacters(in: .whitespacesAndNewlines)
            case "tr":
                if Self.isAcceptableTrackerURL(value), !trackers.contains(value) { trackers.append(value) }
            case "ws":
                if let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    seeds.append(value)
                }
            case "x.pe":
                peers.append(value)
            case "so":
                selection = Self.parseSelection(value)
            default:
                continue
            }
        }

        guard v1 != nil || v2 != nil else { throw .missingInfoHash }
        let hashes = InfoHashes(v1: v1, v2: v2)
        // InfoHashes drops all-zero hashes; a magnet whose only hash is zero identifies nothing.
        guard hashes.v1 != nil || hashes.v2 != nil else { throw .invalidInfoHash(v1 ?? v2 ?? "") }
        infoHashes = hashes
        displayName = (name?.isEmpty ?? true) ? nil : name
        self.trackers = trackers
        webSeeds = seeds
        self.peers = peers
        selectedFileIndices = selection
        uri = trimmed
    }

    /// Builds a canonical magnet URI for a torrent (used by "Copy Magnet Link").
    public static func make(infoHashes: InfoHashes, name: String?, trackers: [String]) -> String {
        var items: [String] = []
        if let v1 = infoHashes.v1 { items.append("xt=urn:btih:\(v1)") }
        if let v2 = infoHashes.v2 { items.append("xt=urn:btmh:1220\(v2)") }
        if let name, !name.isEmpty { items.append("dn=\(percentEncode(name))") }
        for tracker in trackers { items.append("tr=\(percentEncode(tracker))") }
        return "magnet:?" + items.joined(separator: "&")
    }

    static func percentEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func normaliseV1(_ hash: String) -> String? {
        if hash.count == 40, hash.allSatisfy(\.isHexDigit) { return hash.lowercased() }
        if hash.count == 32, let bytes = Base32.decode(hash.uppercased()), bytes.count == 20 {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        return nil
    }

    static func isAcceptableTrackerURL(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https", "udp", "wss"].contains(scheme), url.host() != nil else { return false }
        return true
    }

    static let maximumSelection = 100_000

    static func parseSelection(_ value: String) -> [Int]? {
        var result: [Int] = []
        for part in value.split(separator: ",") {
            // The limit is on the whole list: a short link can repeat a large range thousands of times.
            guard result.count < maximumSelection else { break }
            let bounds = part.split(separator: "-")
            if bounds.count == 1, let n = Int(bounds[0]), n >= 0 { result.append(n) }
            else if bounds.count == 2, let a = Int(bounds[0]), let b = Int(bounds[1]), a >= 0, b >= a, b - a < maximumSelection {
                result.append(contentsOf: (a...b).prefix(maximumSelection - result.count))
            }
        }
        return result.isEmpty ? nil : result
    }
}

/// RFC 4648 base32 decoding (used by legacy magnet links).
enum Base32 {
    static func decode(_ string: String) -> [UInt8]? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var lookup: [Character: UInt8] = [:]
        for (i, c) in alphabet.enumerated() { lookup[c] = UInt8(i) }
        var buffer: UInt32 = 0
        var bits = 0
        var output: [UInt8] = []
        for c in string where c != "=" {
            guard let v = lookup[c] else { return nil }
            buffer = (buffer << 5) | UInt32(v)
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
            }
        }
        return output
    }
}

/// Classifies free-form text the user pasted or dropped.
public enum TorrentInput: Sendable, Hashable {
    case magnet(MagnetLink)
    case remoteTorrent(URL)
    case localFile(URL)

    public static func classify(_ text: String) -> TorrentInput? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let magnet = try? MagnetLink(parsing: trimmed) { return .magnet(magnet) }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() {
            if scheme == "https" || scheme == "http", url.host() != nil { return .remoteTorrent(url) }
            if scheme == "file", url.pathExtension.lowercased() == "torrent" { return .localFile(url) }
        }
        return nil
    }

    /// Finds every magnet link and torrent URL in a block of text (one per line or mixed).
    public static func extractAll(from text: String) -> [TorrentInput] {
        var results: [TorrentInput] = []
        let tokens = text.split(whereSeparator: { $0.isWhitespace || $0 == "\"" || $0 == "<" || $0 == ">" })
        for token in tokens {
            if let input = classify(String(token)), !results.contains(input) { results.append(input) }
        }
        return results
    }
}
