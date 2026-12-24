import Foundation
import SQLite3

public enum SQLiteError: Error, Sendable, CustomStringConvertible {
    case open(String)
    case prepare(String, sql: String)
    case step(String)
    case corrupt(String)

    public var description: String {
        switch self {
        case .open(let m): "open: \(m)"
        case .prepare(let m, let sql): "prepare: \(m) [\(sql.prefix(80))]"
        case .step(let m): "step: \(m)"
        case .corrupt(let m): "corrupt: \(m)"
        }
    }
}

/// Minimal SQLite wrapper. Not thread-safe by itself; owned by an actor.
final class SQLiteConnection {
    private(set) var handle: OpaquePointer?
    private var statementCache: [String: OpaquePointer] = [:]
    let url: URL

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        self.url = url
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let db { sqlite3_close_v2(db) }
            throw SQLiteError.open(message)
        }
        handle = db
        sqlite3_busy_timeout(db, 2_000)
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=NORMAL")
        try execute("PRAGMA foreign_keys=ON")
        // Keep the page cache small: this database is tiny and we target 8 GB Macs.
        try execute("PRAGMA cache_size=-512")
    }

    deinit { close() }

    func close() {
        for (_, stmt) in statementCache { sqlite3_finalize(stmt) }
        statementCache.removeAll()
        if let handle { sqlite3_close_v2(handle) }
        handle = nil
    }

    var lastError: String { handle.map { String(cString: sqlite3_errmsg($0)) } ?? "closed" }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw SQLiteError.step(lastError) }
    }

    func integrityCheck() -> Bool {
        var ok = false
        try? query("PRAGMA quick_check") { row in ok = (row.string(0) == "ok") }
        return ok
    }

    enum Value {
        case int(Int64), double(Double), text(String), blob(Data), null
    }

    struct Row {
        let stmt: OpaquePointer
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
        func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
        func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
        func string(_ i: Int32) -> String? {
            guard let c = sqlite3_column_text(stmt, i) else { return nil }
            return String(cString: c)
        }
        func blob(_ i: Int32) -> Data? {
            guard let p = sqlite3_column_blob(stmt, i) else { return nil }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, i)))
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        if let cached = statementCache[sql] {
            sqlite3_reset(cached)
            sqlite3_clear_bindings(cached)
            return cached
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteError.prepare(lastError, sql: sql)
        }
        statementCache[sql] = stmt
        return stmt
    }

    private func bind(_ values: [Value], to stmt: OpaquePointer) {
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            switch value {
            case .int(let v): sqlite3_bind_int64(stmt, index, v)
            case .double(let v): sqlite3_bind_double(stmt, index, v)
            case .text(let v): sqlite3_bind_text(stmt, index, v, -1, Self.transient)
            case .blob(let v): _ = v.withUnsafeBytes { sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32($0.count), Self.transient) }
            case .null: sqlite3_bind_null(stmt, index)
            }
        }
    }

    func run(_ sql: String, _ values: [Value] = []) throws {
        let stmt = try prepare(sql)
        bind(values, to: stmt)
        let rc = sqlite3_step(stmt)
        sqlite3_reset(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw SQLiteError.step(lastError) }
    }

    func query(_ sql: String, _ values: [Value] = [], row: (Row) throws -> Void) throws {
        let stmt = try prepare(sql)
        bind(values, to: stmt)
        defer { sqlite3_reset(stmt) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { try row(Row(stmt: stmt)) }
            else if rc == SQLITE_DONE { break }
            else { throw SQLiteError.step(lastError) }
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    var userVersion: Int {
        var v = 0
        try? query("PRAGMA user_version") { v = Int($0.int(0)) }
        return v
    }

    /// Online backup to another file (used for the last-known-good copy).
    func backup(to destination: URL) throws {
        var dest: OpaquePointer?
        guard sqlite3_open(destination.path, &dest) == SQLITE_OK, let dest else { throw SQLiteError.open("backup target") }
        defer { sqlite3_close_v2(dest) }
        guard let b = sqlite3_backup_init(dest, "main", handle, "main") else { throw SQLiteError.step("backup init") }
        let step = sqlite3_backup_step(b, -1)
        let finish = sqlite3_backup_finish(b)
        // An incomplete copy (disk full, database busy) must never replace a good backup.
        guard step == SQLITE_DONE, finish == SQLITE_OK else { throw SQLiteError.step("backup incomplete (\(step))") }
    }
}
