import Foundation

/// Works out what "Move Data to Trash" moves: a torrent's own files and nothing else.
///
/// A torrent's folder can hold more than the torrent: files that were there before (the folder
/// already existed), files the user added later, or another torrent's data. A folder goes to the
/// Trash whole only when everything in it belongs to the torrent.
public enum TrashPlanner {
    /// Where another torrent in the library keeps its data.
    public struct Neighbour: Sendable, Hashable {
        public var savePath: String
        public var topNames: Set<String>
        public init(savePath: String, topNames: Set<String>) { self.savePath = savePath; self.topNames = topNames }
    }

    /// - Parameters:
    ///   - files: the torrent's file paths relative to `savePath`, as they are on disk now.
    ///   - infoHashes: used to find the hidden file libtorrent keeps pieces of skipped files in.
    public static func targets(savePath: String, files: [String], infoHashes: [String] = [], neighbours: [Neighbour],
                               fileManager fm: FileManager = .default) -> [URL] {
        let base = URL(fileURLWithPath: savePath, isDirectory: true).standardizedFileURL
        let owned = Set(files.map(key))
        var tops: [String: String] = [:]
        for file in files {
            guard let top = file.split(separator: "/").first.map(String.init), top != "..", top != "." else { continue }
            tops[key(top)] = top
        }
        var sharedTops = Set<String>()
        var foreignRoots = Set<String>()
        for n in neighbours {
            let path = key(URL(fileURLWithPath: n.savePath, isDirectory: true).standardizedFileURL.path)
            if path == key(base.path) { sharedTops.formUnion(n.topNames.map(key)) }
            foreignRoots.insert(path)
            for top in n.topNames { foreignRoots.insert(path + "/" + key(top)) }
        }

        var result: [URL] = []
        for (topKey, top) in tops.sorted(by: { $0.key < $1.key }) where !sharedTops.contains(topKey) {
            result += plan(base.appendingPathComponent(top), relative: topKey, owned: owned, foreignRoots: foreignRoots, fm: fm).targets
        }
        for hash in infoHashes {
            let parts = base.appendingPathComponent(".\(hash.lowercased().prefix(40)).parts")
            if fm.fileExists(atPath: parts.path) { result.append(parts) }
        }
        return result
    }

    private static func plan(_ url: URL, relative: String, owned: Set<String>, foreignRoots: Set<String>,
                             fm: FileManager) -> (targets: [URL], isWhole: Bool) {
        guard let attributes = try? fm.attributesOfItem(atPath: url.path) else { return ([], true) }
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            if owned.contains(relative) { return ([url], true) }
            return ([], isFinderClutter(url.lastPathComponent))
        }
        if foreignRoots.contains(key(url.path)) { return ([], false) }
        guard let names = try? fm.contentsOfDirectory(atPath: url.path) else { return ([], false) }
        var targets: [URL] = []
        var isWhole = true
        for name in names.sorted() {
            let child = plan(url.appendingPathComponent(name), relative: relative + "/" + key(name), owned: owned, foreignRoots: foreignRoots, fm: fm)
            targets += child.targets
            isWhole = isWhole && child.isWhole
        }
        return isWhole ? ([url], true) : (targets, false)
    }

    private static func isFinderClutter(_ name: String) -> Bool {
        name == ".DS_Store" || name == ".localized" || name == "Icon\r" || name.hasPrefix("._")
    }

    /// Mac volumes usually ignore case and Unicode form in names.
    private static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }
}
