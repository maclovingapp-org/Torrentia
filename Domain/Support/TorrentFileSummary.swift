import CryptoKit
import Foundation

/// A minimal, defensive reader for .torrent files, used where libtorrent isn't available
/// (the Quick Look extension). It reads only what a preview shows and never trusts sizes.
public struct TorrentFileSummary: Sendable, Equatable {
    public struct File: Sendable, Equatable {
        public var path: String
        public var size: Int64
    }

    public var name: String
    public var files: [File]
    public var totalSize: Int64
    public var pieceLength: Int64?
    public var isPrivate: Bool
    public var trackers: [String]
    public var webSeeds: [String]
    public var comment: String?
    public var createdBy: String?
    public var creationDate: Date?
    /// "v1", "v2" or "hybrid".
    public var version: String
    /// Hex SHA-1 of the info dictionary, for v1 and hybrid torrents.
    public var infoHashV1: String?

    public enum ParseError: Error, Equatable { case notATorrent, tooLarge }

    /// Large enough for any real torrent's metadata, small enough to keep previews quick.
    public static let maximumBytes = 32 * 1024 * 1024
    static let maximumTrackers = 5_000

    public static func parse(_ data: Data) throws -> TorrentFileSummary {
        guard data.count <= maximumBytes else { throw ParseError.tooLarge }
        var reader = BencodeReader(bytes: [UInt8](data))
        guard case .dictionary(let root)? = try? reader.readValue(), let info = root["info"]?.dictionary else { throw ParseError.notATorrent }

        // The name is repeated in front of every file's path, so an absurdly long one is clipped.
        let name = String((info["name.utf-8"]?.string ?? info["name"]?.string ?? "Untitled").prefix(1024))
        var files: [File] = []
        if let list = info["files"]?.list {
            for entry in list {
                guard let d = entry.dictionary, let length = d["length"]?.integer else { continue }
                let parts = (d["path.utf-8"]?.list ?? d["path"]?.list ?? []).compactMap(\.string)
                if d["attr"]?.string?.contains("p") == true { continue }   // padding
                files.append(File(path: ([name] + parts).joined(separator: "/"), size: max(0, length)))
            }
        } else if let length = info["length"]?.integer {
            files.append(File(path: name, size: max(0, length)))
        }
        if files.isEmpty, let tree = info["file tree"]?.dictionary {
            collect(tree: tree, prefix: [name], into: &files)
        }

        var trackers: [String] = []
        if let tiers = root["announce-list"]?.list {
            var seen = Set<String>()
            for url in tiers.lazy.flatMap({ $0.list ?? [] }) {
                guard trackers.count < maximumTrackers else { break }
                if let s = url.string, seen.insert(s).inserted { trackers.append(s) }
            }
        }
        if let a = root["announce"]?.string, !trackers.contains(a) { trackers.insert(a, at: 0) }
        var seeds: [String] = []
        if let s = root["url-list"]?.string { seeds = [s] } else { seeds = (root["url-list"]?.list ?? []).prefix(maximumTrackers).compactMap(\.string) }

        let hasV1 = info["pieces"] != nil
        let hasV2 = info["meta version"]?.integer == 2
        let version = hasV1 && hasV2 ? "hybrid" : (hasV2 ? "v2" : "v1")
        var hash: String?
        if hasV1, let range = reader.infoRange {
            hash = Insecure.SHA1.hash(data: data.subdata(in: range)).map { String(format: "%02x", $0) }.joined()
        }
        return TorrentFileSummary(
            name: name, files: files, totalSize: files.reduce(0) { total, file in
                let (sum, overflow) = total.addingReportingOverflow(file.size)
                return overflow ? .max : sum
            },
            pieceLength: info["piece length"]?.integer, isPrivate: info["private"]?.integer == 1,
            trackers: trackers, webSeeds: seeds,
            comment: root["comment.utf-8"]?.string ?? root["comment"]?.string,
            createdBy: root["created by"]?.string,
            creationDate: root["creation date"]?.integer.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil },
            version: version, infoHashV1: hash)
    }

    private static func collect(tree: [String: BencodeValue], prefix: [String], into files: inout [File]) {
        for key in tree.keys.sorted() {
            guard let node = tree[key]?.dictionary else { continue }
            if key.isEmpty, let length = node["length"]?.integer {
                files.append(File(path: prefix.joined(separator: "/"), size: max(0, length)))
            } else if files.count < 100_000 {
                collect(tree: node, prefix: prefix + [key], into: &files)
            }
        }
    }
}

enum BencodeValue: Sendable, Equatable {
    case integer(Int64)
    case bytes([UInt8])
    case list([BencodeValue])
    case dictionary([String: BencodeValue])

    var integer: Int64? { if case .integer(let v) = self { return v } else { return nil } }
    var string: String? { if case .bytes(let b) = self { return String(bytes: b, encoding: .utf8) ?? String(bytes: b, encoding: .isoLatin1) } else { return nil } }
    var list: [BencodeValue]? { if case .list(let v) = self { return v } else { return nil } }
    var dictionary: [String: BencodeValue]? { if case .dictionary(let v) = self { return v } else { return nil } }
}

/// Reads bencoded data with depth and length limits. Records where the top-level "info"
/// dictionary sits, so its hash can be computed over the exact original bytes.
struct BencodeReader {
    enum Failure: Error { case malformed }
    let bytes: [UInt8]
    var position = 0
    private var depth = 0
    private var valueCount = 0
    /// Bounds memory: 32 MB of tiny values would otherwise expand to gigabytes.
    static let maximumValues = 4_000_000
    private(set) var infoRange: Range<Int>?

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func readValue() throws -> BencodeValue {
        guard position < bytes.count, depth < 64, valueCount < Self.maximumValues else { throw Failure.malformed }
        valueCount += 1
        switch bytes[position] {
        case UInt8(ascii: "i"):
            position += 1
            let end = try find(UInt8(ascii: "e"))
            guard let text = String(bytes: bytes[position..<end], encoding: .ascii), let v = Int64(text) else { throw Failure.malformed }
            position = end + 1
            return .integer(v)
        case UInt8(ascii: "l"):
            position += 1; depth += 1; defer { depth -= 1 }
            var items: [BencodeValue] = []
            while position < bytes.count, bytes[position] != UInt8(ascii: "e") { items.append(try readValue()) }
            guard position < bytes.count else { throw Failure.malformed }
            position += 1
            return .list(items)
        case UInt8(ascii: "d"):
            let topLevel = depth == 0
            position += 1; depth += 1; defer { depth -= 1 }
            var dict: [String: BencodeValue] = [:]
            while position < bytes.count, bytes[position] != UInt8(ascii: "e") {
                guard case .bytes(let keyBytes) = try readValue() else { throw Failure.malformed }
                let key = String(bytes: keyBytes, encoding: .utf8) ?? ""
                let start = position
                dict[key] = try readValue()
                if topLevel && key == "info" { infoRange = start..<position }
            }
            guard position < bytes.count else { throw Failure.malformed }
            position += 1
            return .dictionary(dict)
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            let colon = try find(UInt8(ascii: ":"))
            guard let text = String(bytes: bytes[position..<colon], encoding: .ascii), let length = Int(text),
                  length >= 0, length <= bytes.count - colon - 1 else { throw Failure.malformed }
            position = colon + 1 + length
            return .bytes(Array(bytes[(colon + 1)..<position]))
        default:
            throw Failure.malformed
        }
    }

    private func find(_ byte: UInt8) throws -> Int {
        var i = position
        while i < bytes.count, i - position <= 20 { if bytes[i] == byte { return i }; i += 1 }
        throw Failure.malformed
    }
}
