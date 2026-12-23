import Foundation
import Testing
@testable import TorrentiaDomain
@testable import TorrentiaPersistence

@Suite("Resume data store")
struct ResumeDataStoreTests {
    private static func bencode(_ tag: String) -> Data { Data("d4:name\(tag.count):\(tag)e".utf8) }

    @Test("Bencoded dictionary heuristic", arguments: [
        ("d4:spam4:eggse", true), ("de", true), ("", false), ("d", false), ("l4:spame", false), ("d4:spam", false),
        ("i42e", false), ("{\"json\":1}", false),
    ])
    func heuristic(text: String, expected: Bool) {
        #expect(ResumeDataStore.looksLikeBencodedDictionary(Data(text.utf8)) == expected)
    }

    @Test("Zero-filled data is not resume data")
    func zeroFilled() {
        #expect(!ResumeDataStore.looksLikeBencodedDictionary(Data(count: 4_096)))
    }

    @Test("Saving rejects data that isn't a bencoded dictionary")
    func rejectsGarbage() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = ResumeDataStore(directory: tmp.url)
        let id = Sample.id("a")
        await #expect(throws: (any Error).self) { try await store.save(Data("garbage".utf8), for: id) }
        #expect(await store.loadAll().entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: tmp.child("\(id.rawValue).resume").path))
    }

    @Test("Saved entries load back sorted by id; unrelated files are ignored")
    func saveAndLoadAll() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = ResumeDataStore(directory: tmp.url)
        let a = Sample.id("a"), b = Sample.id("b"), v2 = TorrentID(Sample.v2)!
        try await store.save(Self.bencode("b"), for: b)
        try await store.save(Self.bencode("a"), for: a)
        try await store.save(Self.bencode("v2"), for: v2)
        try Data("x".utf8).write(to: tmp.child("notes.txt"))
        try Self.bencode("junk").write(to: tmp.child("not-a-hash.resume"))

        let (entries, recoveries) = await store.loadAll()
        #expect(entries.map(\.id) == [v2, a, b].sorted())
        #expect(entries.first { $0.id == a }?.data == Self.bencode("a"))
        #expect(recoveries.isEmpty)
        await store.waitForPendingWrites()
    }

    @Test("A damaged entry is recovered from its backup during loadAll")
    func loadAllRecovers() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = ResumeDataStore(directory: tmp.url)
        let id = Sample.id("c")
        try await store.save(Self.bencode("one"), for: id)
        try await store.save(Self.bencode("two"), for: id)                       // backup = one
        try Data(count: 512).write(to: tmp.child("\(id.rawValue).resume"))        // zero-filled after a crash

        let (entries, recoveries) = await store.loadAll()
        #expect(entries.map(\.data) == [Self.bencode("one")])
        #expect(recoveries.map(\.outcome) == [.restoredFromBackup])
        #expect(recoveries.first?.fileName == "\(id.rawValue).resume")
    }

    @Test("An entry that only has a backup is still loaded")
    func backupOnly() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = ResumeDataStore(directory: tmp.url)
        let id = Sample.id("d")
        try Self.bencode("bak").write(to: tmp.child("\(id.rawValue).resume.bak"))
        let (entries, recoveries) = await store.loadAll()
        #expect(entries.map(\.id) == [id])
        #expect(entries.first?.data == Self.bencode("bak"))
        #expect(recoveries.isEmpty)
    }

    @Test("Unrecoverable entries are preserved and skipped")
    func unrecoverable() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = ResumeDataStore(directory: tmp.url)
        let good = Sample.id("e"), bad = Sample.id("f")
        try await store.save(Self.bencode("good"), for: good)
        try Data("not bencode".utf8).write(to: tmp.child("\(bad.rawValue).resume"))
        let (entries, recoveries) = await store.loadAll()
        #expect(entries.map(\.id) == [good])
        #expect(recoveries.map(\.outcome) == [.startedFresh])
        let corrupt = try FileManager.default.contentsOfDirectory(atPath: tmp.child("Corrupt").path)
        #expect(corrupt.count == 1)
    }

    @Test("recoverFromBackup swaps in the previous copy when the engine rejects the current one")
    func recoverFromBackup() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = ResumeDataStore(directory: tmp.url)
        let id = Sample.id("1")
        try await store.save(Self.bencode("old"), for: id)
        try await store.save(Self.bencode("new"), for: id)

        let (data, recovery) = await store.recoverFromBackup(id)
        #expect(data == Self.bencode("old"))
        #expect(recovery.outcome == .restoredFromBackup)
        #expect(recovery.preservedCopy.flatMap { try? Data(contentsOf: $0) } == Self.bencode("new"))
        #expect(try Data(contentsOf: tmp.child("\(id.rawValue).resume")) == Self.bencode("old"))
    }

    @Test("recoverFromBackup without a backup starts fresh")
    func recoverWithoutBackup() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = ResumeDataStore(directory: tmp.url)
        let id = Sample.id("2")
        try await store.save(Self.bencode("only"), for: id)
        let (data, recovery) = await store.recoverFromBackup(id)
        #expect(data == nil)
        #expect(recovery.outcome == .startedFresh)
        #expect(recovery.preservedCopy != nil)
    }

    @Test("remove() forgets a torrent")
    func remove() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = ResumeDataStore(directory: tmp.url)
        let id = Sample.id("3")
        try await store.save(Self.bencode("x"), for: id)
        try await store.save(Self.bencode("y"), for: id)
        await store.remove(id)
        #expect(await store.loadAll().entries.isEmpty)
    }

    @Test("Session state round-trips with a backup")
    func sessionState() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = ResumeDataStore(directory: tmp.url)
        #expect(await store.loadSessionState().data == nil)
        try await store.saveSessionState(Self.bencode("s1"))
        try await store.saveSessionState(Self.bencode("s2"))
        #expect(await store.loadSessionState().data == Self.bencode("s2"))

        try Data("damaged".utf8).write(to: tmp.child(ResumeDataStore.sessionStateName))
        let result = await store.loadSessionState()
        #expect(result.data == Self.bencode("s1"))
        #expect(result.recovery?.outcome == .restoredFromBackup)
    }

    @Test("Concurrent saves all land and waitForPendingWrites returns")
    func concurrentSaves() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = ResumeDataStore(directory: tmp.url)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<40 {
                group.addTask { try await store.save(Self.bencode("t\(n)"), for: Sample.id(number: n)) }
            }
            try await group.waitForAll()
        }
        await store.waitForPendingWrites()
        #expect(await store.loadAll().entries.count == 40)
    }
}
