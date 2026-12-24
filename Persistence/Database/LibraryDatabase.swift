import Foundation
import TorrentiaDomain
import os

/// An entry in the bounded audit log (imports, automation, remote access). Details are
/// redacted before they reach this type.
public struct AuditEntry: Sendable, Hashable, Identifiable {
    public enum Category: String, Sendable, CaseIterable { case importing = "import", automation, remote, security, recovery }
    public var id: Int64
    public var date: Date
    public var category: Category
    public var event: String
    public var detail: String
    public var succeeded: Bool

    public init(id: Int64 = 0, date: Date = Date(), category: Category, event: String, detail: String, succeeded: Bool) {
        self.id = id; self.date = date; self.category = category; self.event = event; self.detail = detail; self.succeeded = succeeded
    }
}

/// SQLite-backed store for data the engine doesn't own: per-torrent user metadata, RSS
/// download history and failures, the audit log, and cumulative statistics.
///
/// All work happens on the actor's executor (never the main actor). Writes are batched in
/// transactions. A last-known-good copy is made with SQLite's online backup API.
public actor LibraryDatabase {
    private var connection: SQLiteConnection?
    public let url: URL
    public private(set) var recovery: RecoveryEvent?
    private var pendingAudit: [AuditEntry] = []
    private static let log = Logger(subsystem: "com.macloving.torrentia", category: "database")

    public static let auditLimit = 5_000
    public static let failureLimitPerFeed = 50

    public init(url: URL) {
        self.url = url
    }

    var backupURL: URL { url.appendingPathExtension("bak") }

    /// Opens (creating if needed), verifying integrity and recovering from the backup if the
    /// database is damaged. Safe to call more than once.
    @discardableResult
    public func open() throws -> RecoveryEvent? {
        if connection != nil { return nil }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let c = try SQLiteConnection(url: url)
            if c.integrityCheck() {
                connection = c
                try migrate()
                return nil
            }
            c.close()
            throw SQLiteError.corrupt("integrity check failed")
        } catch {
            Self.log.error("Library database unusable: \(String(describing: error), privacy: .public)")
            let preserved = preserveDamagedFiles()
            let fm = FileManager.default
            var outcome: RecoveryEvent.Outcome = .startedFresh
            if fm.fileExists(atPath: backupURL.path) {
                try? fm.copyItem(at: backupURL, to: url)
                if let c = try? SQLiteConnection(url: url), c.integrityCheck() {
                    connection = c
                    outcome = .restoredFromBackup
                } else {
                    try? fm.removeItem(at: url)
                }
            }
            if connection == nil { connection = try SQLiteConnection(url: url) }
            try migrate()
            let event = RecoveryEvent(fileName: url.lastPathComponent, outcome: outcome, preservedCopy: preserved)
            recovery = event
            return event
        }
    }

    private func preserveDamagedFiles() -> URL? {
        let fm = FileManager.default
        let corrupt = url.deletingLastPathComponent().appendingPathComponent("Corrupt", isDirectory: true)
        try? fm.createDirectory(at: corrupt, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        var primaryTarget: URL?
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: url.path + suffix)
            guard fm.fileExists(atPath: source.path) else { continue }
            let target = corrupt.appendingPathComponent(url.lastPathComponent + suffix + ".\(stamp)-\(UUID().uuidString.prefix(6)).corrupt")
            try? fm.moveItem(at: source, to: target)
            if suffix.isEmpty { primaryTarget = target }
        }
        return primaryTarget
    }

    private func db() throws -> SQLiteConnection {
        if connection == nil { try open() }
        guard let connection else { throw SQLiteError.open("not open") }
        return connection
    }

    private func migrate() throws {
        let c = try db()
        if c.userVersion < 1 {
            try c.transaction {
                try c.execute("""
                CREATE TABLE IF NOT EXISTS torrent_meta (id TEXT PRIMARY KEY, json BLOB NOT NULL, updated REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS download_history (key TEXT PRIMARY KEY, rule_id TEXT, title TEXT, date REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS feed_failures (id TEXT PRIMARY KEY, feed_id TEXT NOT NULL, date REAL NOT NULL, message TEXT NOT NULL);
                CREATE INDEX IF NOT EXISTS feed_failures_feed ON feed_failures(feed_id, date);
                CREATE TABLE IF NOT EXISTS audit_log (id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, category TEXT NOT NULL,
                    event TEXT NOT NULL, detail TEXT NOT NULL, succeeded INTEGER NOT NULL);
                CREATE INDEX IF NOT EXISTS audit_log_category ON audit_log(category, date);
                CREATE TABLE IF NOT EXISTS stats (key TEXT PRIMARY KEY, value INTEGER NOT NULL);
                PRAGMA user_version = 1;
                """)
            }
        }
    }

    // MARK: Torrent metadata

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    public func allMetadata() throws -> [TorrentID: TorrentUserMetadata] {
        var result: [TorrentID: TorrentUserMetadata] = [:]
        try db().query("SELECT id, json FROM torrent_meta") { row in
            guard let idText = row.string(0), let id = TorrentID(idText), let data = row.blob(1),
                  let meta = try? Self.decoder.decode(TorrentUserMetadata.self, from: data) else { return }
            result[id] = meta
        }
        return result
    }

    /// Batched upsert in one transaction.
    public func setMetadata(_ items: [TorrentID: TorrentUserMetadata]) throws {
        guard !items.isEmpty else { return }
        let c = try db()
        let now = Date().timeIntervalSince1970
        try c.transaction {
            for (id, meta) in items {
                let data = try Self.encoder.encode(meta)
                try c.run("INSERT INTO torrent_meta(id, json, updated) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET json=excluded.json, updated=excluded.updated",
                          [.text(id.rawValue), .blob(data), .double(now)])
            }
        }
    }

    public func removeMetadata(_ ids: [TorrentID]) throws {
        let c = try db()
        try c.transaction {
            for id in ids { try c.run("DELETE FROM torrent_meta WHERE id=?", [.text(id.rawValue)]) }
        }
    }

    // MARK: RSS history

    public func downloadHistoryKeys() throws -> Set<String> {
        var keys = Set<String>()
        try db().query("SELECT key FROM download_history") { if let k = $0.string(0) { keys.insert(k) } }
        return keys
    }

    public func recordDownloads(_ entries: [(key: String, ruleID: UUID?, title: String)]) throws {
        let c = try db()
        let now = Date().timeIntervalSince1970
        try c.transaction {
            for e in entries {
                try c.run("INSERT OR REPLACE INTO download_history(key, rule_id, title, date) VALUES(?,?,?,?)",
                          [.text(e.key), e.ruleID.map { .text($0.uuidString) } ?? .null, .text(e.title), .double(now)])
            }
        }
    }

    public func clearDownloadHistory(ruleID: UUID?) throws {
        if let ruleID { try db().run("DELETE FROM download_history WHERE rule_id=?", [.text(ruleID.uuidString)]) }
        else { try db().run("DELETE FROM download_history") }
    }

    public func recordFailure(_ failure: FeedFailure) throws {
        let c = try db()
        try c.transaction {
            try c.run("INSERT OR REPLACE INTO feed_failures(id, feed_id, date, message) VALUES(?,?,?,?)",
                      [.text(failure.id.uuidString), .text(failure.feedID.uuidString), .double(failure.date.timeIntervalSince1970), .text(failure.message)])
            try c.run("""
                DELETE FROM feed_failures WHERE feed_id=? AND id NOT IN
                (SELECT id FROM feed_failures WHERE feed_id=? ORDER BY date DESC LIMIT \(Self.failureLimitPerFeed))
                """, [.text(failure.feedID.uuidString), .text(failure.feedID.uuidString)])
        }
    }

    public func failures(feedID: UUID?) throws -> [FeedFailure] {
        var result: [FeedFailure] = []
        let sql = feedID == nil ? "SELECT id, feed_id, date, message FROM feed_failures ORDER BY date DESC LIMIT 200"
            : "SELECT id, feed_id, date, message FROM feed_failures WHERE feed_id=? ORDER BY date DESC LIMIT 200"
        try db().query(sql, feedID.map { [.text($0.uuidString)] } ?? []) { row in
            guard let id = row.string(0).flatMap(UUID.init), let feed = row.string(1).flatMap(UUID.init) else { return }
            result.append(FeedFailure(id: id, feedID: feed, date: Date(timeIntervalSince1970: row.double(2)), message: row.string(3) ?? ""))
        }
        return result
    }

    public func clearFailures(feedID: UUID?) throws {
        if let feedID { try db().run("DELETE FROM feed_failures WHERE feed_id=?", [.text(feedID.uuidString)]) }
        else { try db().run("DELETE FROM feed_failures") }
    }

    // MARK: Audit log (bounded)

    /// Buffers an entry; entries are written in batches by `flushAudit()` or when the buffer fills.
    public func audit(_ entry: AuditEntry) {
        pendingAudit.append(entry)
        if pendingAudit.count >= 32 { try? flushAudit() }
    }

    public func flushAudit() throws {
        guard !pendingAudit.isEmpty else { return }
        let c = try db()
        let batch = pendingAudit
        pendingAudit.removeAll()
        try c.transaction {
            for e in batch {
                try c.run("INSERT INTO audit_log(date, category, event, detail, succeeded) VALUES(?,?,?,?,?)",
                          [.double(e.date.timeIntervalSince1970), .text(e.category.rawValue), .text(e.event), .text(e.detail), .int(e.succeeded ? 1 : 0)])
            }
            try c.run("DELETE FROM audit_log WHERE id <= (SELECT MAX(id) FROM audit_log) - \(Self.auditLimit)")
        }
    }

    public func auditEntries(category: AuditEntry.Category?, limit: Int = 500) throws -> [AuditEntry] {
        try flushAudit()
        var result: [AuditEntry] = []
        let sql = category == nil
            ? "SELECT id, date, category, event, detail, succeeded FROM audit_log ORDER BY id DESC LIMIT \(limit)"
            : "SELECT id, date, category, event, detail, succeeded FROM audit_log WHERE category=? ORDER BY id DESC LIMIT \(limit)"
        try db().query(sql, category.map { [.text($0.rawValue)] } ?? []) { row in
            result.append(AuditEntry(id: row.int(0), date: Date(timeIntervalSince1970: row.double(1)),
                                     category: AuditEntry.Category(rawValue: row.string(2) ?? "") ?? .security,
                                     event: row.string(3) ?? "", detail: row.string(4) ?? "", succeeded: row.int(5) != 0))
        }
        return result
    }

    public func clearAudit(category: AuditEntry.Category?) throws {
        pendingAudit.removeAll { category == nil || $0.category == category }
        if let category { try db().run("DELETE FROM audit_log WHERE category=?", [.text(category.rawValue)]) }
        else { try db().run("DELETE FROM audit_log") }
    }

    // MARK: Statistics

    public func addToStat(_ key: String, _ delta: Int64) throws {
        guard delta != 0 else { return }
        try db().run("INSERT INTO stats(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = value + excluded.value",
                     [.text(key), .int(delta)])
    }

    public func setStat(_ key: String, _ value: Int64) throws {
        try db().run("INSERT INTO stats(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                     [.text(key), .int(value)])
    }

    public func stat(_ key: String) throws -> Int64 {
        var v: Int64 = 0
        try db().query("SELECT value FROM stats WHERE key=?", [.text(key)]) { v = $0.int(0) }
        return v
    }

    // MARK: Maintenance

    /// Writes pending entries and refreshes the last-known-good backup.
    public func checkpointAndBackup() throws {
        try flushAudit()
        let c = try db()
        try? c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        guard c.integrityCheck() else { return }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".library-backup-\(UUID().uuidString)")
        do { try c.backup(to: tmp) } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        if FileManager.default.fileExists(atPath: backupURL.path) {
            _ = try FileManager.default.replaceItemAt(backupURL, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: backupURL)
        }
    }

    public func close() {
        try? flushAudit()
        connection?.close()
        connection = nil
    }
}
