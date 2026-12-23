import Foundation
import Testing
@testable import TorrentiaDomain
@testable import TorrentiaPersistence

@Suite("Library database")
struct LibraryDatabaseTests {
    private func openDatabase(in tmp: TemporaryDirectory) async throws -> LibraryDatabase {
        let db = LibraryDatabase(url: tmp.child("library.db"))
        try await db.open()
        return db
    }

    // MARK: Opening

    @Test("Opening creates the database; opening again is a no-op")
    func open() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = LibraryDatabase(url: tmp.child("sub/dir/library.db"))
        #expect(try await db.open() == nil)
        #expect(try await db.open() == nil)
        #expect(FileManager.default.fileExists(atPath: tmp.child("sub/dir/library.db").path))
        #expect(await db.recovery == nil)
        await db.close()
    }

    @Test("Calls before open() open the database lazily")
    func lazyOpen() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = LibraryDatabase(url: tmp.child("library.db"))
        try await db.addToStat("x", 1)
        #expect(try await db.stat("x") == 1)
        await db.close()
    }

    // MARK: Metadata

    @Test("Metadata upserts, batches, and removals")
    func metadata() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        let a = Sample.id("a"), b = Sample.id("b")
        let label = UUID()
        try await db.setMetadata([a: TorrentUserMetadata(labelIDs: [label], notes: "first")])
        #expect(try await db.allMetadata()[a]?.notes == "first")

        try await db.setMetadata([a: TorrentUserMetadata(notes: "second", seedingLimits: SeedingLimits(ratio: 2)),
                                  b: TorrentUserMetadata(sourceDescription: "Magnet")])
        let all = try await db.allMetadata()
        #expect(all.count == 2)
        #expect(all[a]?.notes == "second")
        #expect(all[a]?.labelIDs.isEmpty == true)
        #expect(all[a]?.seedingLimits?.ratio == 2)
        #expect(all[b]?.sourceDescription == "Magnet")

        try await db.setMetadata([:])
        try await db.removeMetadata([a, Sample.id("c")])
        #expect(Array(try await db.allMetadata().keys) == [b])
        await db.close()
    }

    @Test("A large batch is written in one go")
    func metadataBatch() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        let batch = Dictionary(uniqueKeysWithValues: (0..<500).map { (Sample.id(number: $0), TorrentUserMetadata(notes: "n\($0)")) })
        try await db.setMetadata(batch)
        let loaded = try await db.allMetadata()
        #expect(loaded.count == 500)
        #expect(loaded[Sample.id(number: 499)]?.notes == "n499")
        await db.close()
    }

    @Test("Data survives closing and reopening")
    func persistence() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        try await db.setMetadata([Sample.id("a"): TorrentUserMetadata(notes: "kept")])
        try await db.addToStat("uploaded", 42)
        await db.close()

        let reopened = try await openDatabase(in: tmp)
        #expect(try await reopened.allMetadata()[Sample.id("a")]?.notes == "kept")
        #expect(try await reopened.stat("uploaded") == 42)
        await reopened.close()
    }

    // MARK: RSS history and failures

    @Test("Download history records, replaces and clears keys")
    func downloadHistory() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        let ruleA = UUID(), ruleB = UUID()
        try await db.recordDownloads([(key: "k1", ruleID: ruleA, title: "One"), (key: "k2", ruleID: ruleB, title: "Two"),
                                      (key: "hash:abc", ruleID: nil, title: "Three")])
        try await db.recordDownloads([(key: "k1", ruleID: ruleA, title: "One again")])
        #expect(try await db.downloadHistoryKeys() == ["k1", "k2", "hash:abc"])

        try await db.clearDownloadHistory(ruleID: ruleA)
        #expect(try await db.downloadHistoryKeys() == ["k2", "hash:abc"])
        try await db.clearDownloadHistory(ruleID: nil)
        #expect(try await db.downloadHistoryKeys().isEmpty)
        await db.close()
    }

    @Test("Feed failures are bounded to 50 per feed, newest kept")
    func feedFailures() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        let feedA = UUID(), feedB = UUID()
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for i in 0..<60 {
            try await db.recordFailure(FeedFailure(feedID: feedA, date: base.addingTimeInterval(Double(i)), message: "A\(i)"))
        }
        for i in 0..<5 {
            try await db.recordFailure(FeedFailure(feedID: feedB, date: base.addingTimeInterval(Double(i)), message: "B\(i)"))
        }
        let a = try await db.failures(feedID: feedA)
        #expect(a.count == LibraryDatabase.failureLimitPerFeed)
        #expect(a.first?.message == "A59")
        #expect(a.last?.message == "A10")
        #expect(a.allSatisfy { $0.feedID == feedA })
        #expect(zip(a, a.dropFirst()).allSatisfy { $0.date >= $1.date })
        #expect(try await db.failures(feedID: feedB).count == 5)
        #expect(try await db.failures(feedID: nil).count == 55)

        try await db.clearFailures(feedID: feedA)
        #expect(try await db.failures(feedID: feedA).isEmpty)
        #expect(try await db.failures(feedID: nil).count == 5)
        try await db.clearFailures(feedID: nil)
        #expect(try await db.failures(feedID: nil).isEmpty)
        await db.close()
    }

    @Test("Failure fields round-trip")
    func failureFields() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        let failure = FeedFailure(feedID: UUID(), date: Date(timeIntervalSince1970: 1_700_000_123.5), message: "HTTP 503 “busy”")
        try await db.recordFailure(failure)
        #expect(try await db.failures(feedID: failure.feedID) == [failure])
        await db.close()
    }

    // MARK: Audit log

    @Test("Audit entries are buffered, flushed on read, filtered and newest first")
    func audit() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        for i in 0..<5 {
            await db.audit(AuditEntry(category: .importing, event: "import-\(i)", detail: "d\(i)", succeeded: i % 2 == 0))
        }
        await db.audit(AuditEntry(category: .remote, event: "login", detail: "ok", succeeded: true))

        let all = try await db.auditEntries(category: nil)
        #expect(all.count == 6)
        #expect(all.first?.event == "login")
        #expect(zip(all, all.dropFirst()).allSatisfy { $0.id > $1.id })

        let imports = try await db.auditEntries(category: .importing, limit: 2)
        #expect(imports.map(\.event) == ["import-4", "import-3"])
        #expect(imports.first?.succeeded == true)
        #expect(imports.last?.succeeded == false)

        try await db.clearAudit(category: .importing)
        #expect(try await db.auditEntries(category: nil).map(\.event) == ["login"])
        try await db.clearAudit(category: nil)
        #expect(try await db.auditEntries(category: nil).isEmpty)
        await db.close()
    }

    @Test("Clearing drops buffered entries too")
    func clearBuffered() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        await db.audit(AuditEntry(category: .security, event: "pending", detail: "", succeeded: true))
        try await db.clearAudit(category: .security)
        #expect(try await db.auditEntries(category: nil).isEmpty)
        await db.close()
    }

    @Test("The audit log keeps at most 5,000 entries")
    func auditBounded() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        let total = LibraryDatabase.auditLimit + 100
        for i in 0..<total {
            await db.audit(AuditEntry(category: .automation, event: "e\(i)", detail: "", succeeded: true))
        }
        try await db.flushAudit()
        let entries = try await db.auditEntries(category: nil, limit: 10_000)
        #expect(entries.count <= LibraryDatabase.auditLimit)
        #expect(entries.count >= LibraryDatabase.auditLimit - 32)
        #expect(entries.first?.event == "e\(total - 1)")
        #expect(!entries.contains { $0.event == "e0" })
        await db.close()
    }

    // MARK: Statistics

    @Test("Statistics accumulate")
    func stats() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        #expect(try await db.stat("downloaded") == 0)
        try await db.addToStat("downloaded", 100)
        try await db.addToStat("downloaded", 250)
        try await db.addToStat("downloaded", 0)
        try await db.addToStat("downloaded", -50)
        try await db.addToStat("uploaded", Int64.max / 2)
        #expect(try await db.stat("downloaded") == 300)
        #expect(try await db.stat("uploaded") == Int64.max / 2)
        await db.close()
    }

    // MARK: Backup and recovery

    @Test("checkpointAndBackup writes library.db.bak and refreshes it")
    func backup() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        try await db.addToStat("x", 1)
        try await db.checkpointAndBackup()
        let backup = tmp.child("library.db.bak")
        #expect(FileManager.default.fileExists(atPath: backup.path))
        try await db.addToStat("x", 1)
        try await db.checkpointAndBackup()
        #expect(FileManager.default.fileExists(atPath: backup.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path).filter { $0.hasPrefix(".library-backup-") }
        #expect(leftovers.isEmpty)
        await db.close()

        // The backup is a usable database with the latest checkpointed data.
        let copy = LibraryDatabase(url: backup)
        #expect(try await copy.stat("x") == 2)
        await copy.close()
    }

    @Test("A corrupted database is preserved and restored from the backup")
    func restoreCorrupted() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        try await db.setMetadata([Sample.id("a"): TorrentUserMetadata(notes: "backed up")])
        try await db.checkpointAndBackup()
        try await db.setMetadata([Sample.id("b"): TorrentUserMetadata(notes: "after backup")])
        await db.close()

        let garbage = Data(repeating: 0xAB, count: 8_192)
        try garbage.write(to: tmp.child("library.db"))

        let reopened = LibraryDatabase(url: tmp.child("library.db"))
        let event = try #require(try await reopened.open())
        #expect(event.outcome == .restoredFromBackup)
        #expect(event.fileName == "library.db")
        #expect(await reopened.recovery == event)
        let preserved = try #require(event.preservedCopy)
        #expect(preserved.deletingLastPathComponent().lastPathComponent == "Corrupt")
        #expect(try Data(contentsOf: preserved) == garbage)

        let restored = try await reopened.allMetadata()
        #expect(restored[Sample.id("a")]?.notes == "backed up")
        #expect(restored[Sample.id("b")] == nil)
        // The restored database is fully usable.
        try await reopened.addToStat("after", 1)
        #expect(try await reopened.stat("after") == 1)
        await reopened.close()
    }

    @Test("A corrupted database without a backup starts fresh, keeping the damaged file")
    func freshWithoutBackup() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let db = try await openDatabase(in: tmp)
        try await db.setMetadata([Sample.id("a"): TorrentUserMetadata(notes: "lost")])
        await db.close()

        let garbage = Data("this is not a SQLite database, just some text".utf8) + Data(repeating: 0x42, count: 4_096)
        try garbage.write(to: tmp.child("library.db"))

        let reopened = LibraryDatabase(url: tmp.child("library.db"))
        let event = try #require(try await reopened.open())
        #expect(event.outcome == .startedFresh)
        let preserved = try #require(event.preservedCopy)
        #expect(try Data(contentsOf: preserved) == garbage)
        #expect(try await reopened.allMetadata().isEmpty)
        try await reopened.setMetadata([Sample.id("b"): TorrentUserMetadata(notes: "new")])
        #expect(try await reopened.allMetadata().count == 1)
        await reopened.close()
    }

    @Test("A damaged backup doesn't block starting fresh")
    func damagedBackup() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        try Data(repeating: 0x01, count: 4_096).write(to: tmp.child("library.db"))
        try Data(repeating: 0x02, count: 4_096).write(to: tmp.child("library.db.bak"))
        let db = LibraryDatabase(url: tmp.child("library.db"))
        let event = try #require(try await db.open())
        #expect(event.outcome == .startedFresh)
        try await db.addToStat("x", 3)
        #expect(try await db.stat("x") == 3)
        await db.close()
    }
}
