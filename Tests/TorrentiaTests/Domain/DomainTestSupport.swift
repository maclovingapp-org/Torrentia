import Foundation
@testable import TorrentiaDomain

/// Shared builders for Domain and Persistence tests.
enum Sample {
    /// A 40-character v1 hash made of one repeated hex digit (never all zeros).
    static func hex40(_ digit: Character) -> String { String(repeating: digit, count: 40) }
    static func hex64(_ digit: Character) -> String { String(repeating: digit, count: 64) }

    static func id(_ digit: Character) -> TorrentID { TorrentID(hex40(digit))! }

    /// Deterministic, distinct ids ordered by `n` (1-based to avoid the zero hash).
    static func id(number n: Int) -> TorrentID { TorrentID(String(format: "%040lx", n + 1))! }

    static let v1 = "c12fe1c06bba254a9dc9f519b335aa7c1367a88a"
    /// RFC 4648 base32 encoding of `v1`'s 20 bytes.
    static let v1Base32 = "YEX6DQDLXISUVHOJ6UM3GNNKPQJWPKEK"
    static let v2 = "5f1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f8"

    static func snapshot(
        _ id: TorrentID = Sample.id("a"),
        name: String = "Torrent",
        activity: TorrentActivity = .downloading,
        configure: (inout TorrentSnapshot) -> Void = { _ in }
    ) -> TorrentSnapshot {
        var s = TorrentSnapshot(id: id, infoHashes: InfoHashes(v1: id.rawValue, v2: nil), name: name, activity: activity)
        configure(&s)
        return s
    }

    static func file(_ path: String, index: Int = 0, size: Int64 = 1, attributes: FileAttributes = []) -> TorrentFileInfo {
        TorrentFileInfo(index: index, path: path, rawPath: path, size: size, attributes: attributes)
    }

    /// A UTC Gregorian date for readable fixtures.
    static func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, _ s: Int = 0,
                     timeZone: String = "UTC") -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone)!
        return calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!
    }
}

/// A unique scratch directory under the system temporary directory. Call `remove()` in a
/// `defer` so the directory lives exactly as long as the test.
final class TemporaryDirectory: Sendable {
    let url: URL

    init(_ label: String = "TorrentiaTests") {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func child(_ name: String) -> URL { url.appendingPathComponent(name) }

    func remove() { try? FileManager.default.removeItem(at: url) }
}
