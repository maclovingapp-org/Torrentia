import Foundation
import os

/// A persisted security-scoped bookmark for a user-chosen location.
public struct BookmarkRecord: Sendable, Codable, Hashable, Identifiable {
    public enum Role: String, Sendable, Codable, CaseIterable {
        case downloadFolder, watchedFolder, creationSource, script, movedData, app, other
    }

    public var id: String            // stable key
    public var role: Role
    public var path: String          // last resolved path, for display and prefix lookup
    public var data: Data
    public var created: Date

    public init(id: String, role: Role, path: String, data: Data, created: Date = Date()) {
        self.id = id; self.role = role; self.path = path; self.data = data; self.created = created
    }
}

public enum BookmarkError: Error, Sendable, LocalizedError {
    case unknownKey
    case unresolvable(String)
    case accessDenied(String)

    public var errorDescription: String? {
        switch self {
        case .unknownKey: String(localized: "Torrentia doesn’t have permission for that folder yet.")
        case .unresolvable(let path): String(localized: "The folder “\(path)” can’t be found. It may be on a disconnected drive.")
        case .accessDenied(let path): String(localized: "Torrentia no longer has permission to use “\(path)”. Choose the folder again to restore access.")
        }
    }
}

/// Stores security-scoped bookmarks so sandboxed Torrentia keeps access to folders the user
/// picked in an open panel — download destinations, watched folders, torrent-creation
/// sources, scripts, and moved data — across launches.
public actor BookmarkStore {
    private let document: JSONDocument<[BookmarkRecord]>
    private var records: [String: BookmarkRecord] = [:]
    private var activeAccess: [String: URL] = [:]
    public private(set) var recovery: RecoveryEvent?
    private static let log = Logger(subsystem: "com.macloving.torrentia", category: "bookmarks")
    /// Tests run outside the sandbox and can use plain bookmarks.
    private let securityScoped: Bool

    public init(directory: URL, securityScoped: Bool = true) {
        document = JSONDocument(store: AtomicFileStore(directory: directory), name: "bookmarks.json")
        self.securityScoped = securityScoped
    }

    public func load() {
        let result = document.load()
        recovery = result.recovery
        records = Dictionary(uniqueKeysWithValues: (result.value ?? []).map { ($0.id, $0) })
    }

    public var all: [BookmarkRecord] { records.values.sorted { $0.created < $1.created } }

    public func record(for key: String) -> BookmarkRecord? { records[key] }

    /// Creates (or replaces) a bookmark for a URL obtained from an open panel.
    @discardableResult
    public func remember(_ url: URL, role: BookmarkRecord.Role, key: String? = nil) throws -> BookmarkRecord {
        let options: URL.BookmarkCreationOptions = securityScoped ? [.withSecurityScope] : []
        let data = try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
        let id = key ?? "\(role.rawValue):\(url.standardizedFileURL.path)"
        let record = BookmarkRecord(id: id, role: role, path: url.standardizedFileURL.path, data: data)
        records[id] = record
        try persist()
        return record
    }

    public func forget(_ key: String) throws {
        if let url = activeAccess.removeValue(forKey: key), securityScoped { url.stopAccessingSecurityScopedResource() }
        records.removeValue(forKey: key)
        try persist()
    }

    /// Resolves a bookmark and begins security-scoped access (idempotent per key).
    /// Stale bookmarks are refreshed automatically.
    public func access(_ key: String) throws -> URL {
        if let url = activeAccess[key] { return url }
        guard var record = records[key] else { throw BookmarkError.unknownKey }
        var stale = false
        let options: URL.BookmarkResolutionOptions = securityScoped ? [.withSecurityScope, .withoutUI] : [.withoutUI]
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: record.data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            throw BookmarkError.unresolvable(record.path)
        }
        if securityScoped, !url.startAccessingSecurityScopedResource() {
            throw BookmarkError.accessDenied(record.path)
        }
        activeAccess[key] = url
        if stale || url.standardizedFileURL.path != record.path {
            let creation: URL.BookmarkCreationOptions = securityScoped ? [.withSecurityScope] : []
            if let fresh = try? url.bookmarkData(options: creation, includingResourceValuesForKeys: nil, relativeTo: nil) {
                record.data = fresh
            }
            record.path = url.standardizedFileURL.path
            records[key] = record
            try? persist()
        }
        return url
    }

    /// Finds the bookmark that grants access to `path` (the longest matching folder prefix)
    /// and starts accessing it. Returns nil if Torrentia has no bookmark covering the path.
    @discardableResult
    public func accessCovering(path: String) -> URL? {
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        let candidates = records.values.filter { target == $0.path || target.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/") }
        guard let best = candidates.max(by: { $0.path.count < $1.path.count }) else { return nil }
        return try? access(best.id)
    }

    public func isCovered(path: String) -> Bool {
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        return records.values.contains { target == $0.path || target.hasPrefix($0.path + "/") }
    }

    public func stopAll() {
        if securityScoped { activeAccess.values.forEach { $0.stopAccessingSecurityScopedResource() } }
        activeAccess.removeAll()
    }

    private func persist() throws {
        try document.save(all)
    }
}
