import Foundation

/// The ".part" suffix Torrentia can give unfinished files, so other apps don't open half a
/// file. libtorrent has no built-in support, so Torrentia renames files itself: on when a
/// torrent's files are known, off again as each file completes.
public enum PartSuffix {
    public static let suffix = ".part"

    public static func has(_ path: String) -> Bool { path.hasSuffix(suffix) && path.count > suffix.count }
    public static func adding(to path: String) -> String { has(path) ? path : path + suffix }
    public static func removing(from path: String) -> String { has(path) ? String(path.dropLast(suffix.count)) : path }

    /// Files that should get the suffix: unfinished, non-empty, not padding, not already marked.
    public static func renamesToMark(_ files: [FileStatus]) -> [(index: Int, path: String)] {
        files.filter { !$0.isComplete && $0.size > 0 && !$0.attributes.contains(.padFile) && !has($0.path) }
            .map { ($0.index, adding(to: $0.path)) }
    }

    /// Files whose suffix should come off: finished ones, or all of them when the feature is
    /// being turned off.
    public static func renamesToUnmark(_ files: [FileStatus], includingUnfinished: Bool) -> [(index: Int, path: String)] {
        files.filter { has($0.path) && (includingUnfinished || $0.isComplete) }
            .map { ($0.index, removing(from: $0.path)) }
    }
}

/// Renaming a whole torrent: its top-level folder, or its single file.
public enum TorrentRenamer {
    public struct Plan: Equatable, Sendable {
        /// New relative path for each file that changes.
        public var renames: [Int: String]
        /// The new top-level name on disk, which also becomes the torrent's display name.
        public var topName: String
    }

    /// Plans the renames, or returns nil if the name isn't usable or nothing would change.
    /// A single file keeps its extension (and any ".part" suffix) when the new name has none.
    public static func plan(files: [FileStatus], newName raw: String) -> Plan? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0"), let first = files.first else { return nil }

        if files.count == 1, !first.path.contains("/") {
            let marked = PartSuffix.has(first.path)
            let base = PartSuffix.removing(from: first.path)
            let ext = (base as NSString).pathExtension
            var target = name
            if !ext.isEmpty, (name as NSString).pathExtension.lowercased() != ext.lowercased() { target += "." + ext }
            guard target != base else { return nil }
            return Plan(renames: [first.index: marked ? PartSuffix.adding(to: target) : target], topName: target)
        }

        guard let top = first.path.split(separator: "/", maxSplits: 1).first.map(String.init), name != top else { return nil }
        var renames: [Int: String] = [:]
        for file in files where file.path.hasPrefix(top + "/") {
            renames[file.index] = name + file.path.dropFirst(top.count)
        }
        return renames.isEmpty ? nil : Plan(renames: renames, topName: name)
    }
}

/// Web seed (BEP 19) URL lists as edited in the Edit Trackers sheet.
public enum WebSeedList {
    public static func parse(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public static func isValid(_ url: String) -> Bool {
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = u.host(), !host.isEmpty else { return false }
        return true
    }

    public static func diff(old: [String], new: [String]) -> (added: [String], removed: [String]) {
        let o = Set(old), n = Set(new)
        return (new.filter { !o.contains($0) }, old.filter { !n.contains($0) })
    }
}
