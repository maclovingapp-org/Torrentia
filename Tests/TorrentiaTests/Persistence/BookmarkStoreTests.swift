import Foundation
import Testing
@testable import TorrentiaPersistence

@Suite("Bookmark storage")
struct BookmarkStoreTests {
    /// A scratch directory holding `bookmarks.json` plus some folders to bookmark.
    private struct Fixture {
        let tmp = TemporaryDirectory("BookmarkStoreTests")
        var storeDirectory: URL { tmp.child("Store") }

        func folder(_ relative: String) throws -> URL {
            let url = tmp.child("Folders").appendingPathComponent(relative, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        func store() async -> BookmarkStore {
            let store = BookmarkStore(directory: storeDirectory, securityScoped: false)
            await store.load()
            return store
        }
    }

    private func path(_ url: URL) -> String { url.standardizedFileURL.path }

    @Test("Remember, access and forget a folder")
    func lifecycle() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let downloads = try f.folder("Downloads")
        let store = await f.store()

        let record = try await store.remember(downloads, role: .downloadFolder)
        #expect(record.id == "downloadFolder:\(path(downloads))")
        #expect(record.path == path(downloads))
        #expect(await store.record(for: record.id) == record)

        let url = try await store.access(record.id)
        #expect(path(url) == path(downloads))
        #expect(try await store.access(record.id) == url)          // idempotent

        try await store.forget(record.id)
        #expect(await store.record(for: record.id) == nil)
        #expect(await store.all.isEmpty)
    }

    @Test("Explicit keys replace earlier records")
    func explicitKeys() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let first = try f.folder("One"), second = try f.folder("Two")
        let store = await f.store()
        try await store.remember(first, role: .watchedFolder, key: "watched")
        try await store.remember(second, role: .watchedFolder, key: "watched")
        #expect(await store.all.count == 1)
        #expect(await store.record(for: "watched")?.path == path(second))
    }

    @Test("Bookmarks persist across store instances")
    func persistence() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let movies = try f.folder("Movies"), music = try f.folder("Music")
        let store = await f.store()
        try await store.remember(movies, role: .downloadFolder, key: "movies")
        try await store.remember(music, role: .script, key: "music")
        try await store.forget("music")

        let reloaded = await f.store()
        #expect(await reloaded.recovery == nil)
        #expect(await reloaded.all.map(\.id) == ["movies"])
        #expect(path(try await reloaded.access("movies")) == path(movies))
    }

    @Test("Records are listed oldest first")
    func ordering() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let store = await f.store()
        for name in ["c", "a", "b"] { try await store.remember(try f.folder(name), role: .other, key: name) }
        #expect(await store.all.map(\.id) == ["c", "a", "b"])
    }

    @Test("Unknown keys throw")
    func unknownKey() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let store = await f.store()
        let error = await #expect(throws: BookmarkError.self) { try await store.access("nope") }
        guard case .unknownKey? = error else { Issue.record("expected .unknownKey, got \(String(describing: error))"); return }
        #expect(error?.errorDescription?.isEmpty == false)
        try await store.forget("nope")                               // forgetting an unknown key is harmless
    }

    @Test("The longest covering bookmark wins")
    func covering() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let root = try f.folder("Media"), tv = try f.folder("Media/TV")
        _ = try f.folder("MediaExtra")
        let store = await f.store()
        try await store.remember(root, role: .downloadFolder, key: "root")
        try await store.remember(tv, role: .downloadFolder, key: "tv")

        let inTV = await store.accessCovering(path: path(tv) + "/Show/S01E01.mkv")
        #expect(inTV.map(path) == path(tv))
        let inRoot = await store.accessCovering(path: path(root) + "/Movies/film.mkv")
        #expect(inRoot.map(path) == path(root))
        #expect(await store.accessCovering(path: path(root)).map(path) == path(root))
        #expect(await store.accessCovering(path: path(root) + "/TV/../Other").map(path) == path(root))
        // A sibling that merely shares the prefix isn't covered.
        #expect(await store.accessCovering(path: path(root) + "Extra/file") == nil)
        #expect(await store.accessCovering(path: "/somewhere/else") == nil)

        #expect(await store.isCovered(path: path(tv) + "/x"))
        #expect(await store.isCovered(path: path(root)))
        #expect(!(await store.isCovered(path: path(root) + "Extra")))
        #expect(!(await store.isCovered(path: "/")))
    }

    @Test("A moved folder still resolves and its stored path is updated")
    func movedFolder() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let original = try f.folder("Before")
        try Data("keep".utf8).write(to: original.appendingPathComponent("file.txt"))
        let store = await f.store()
        try await store.remember(original, role: .movedData, key: "data")

        let moved = f.tmp.child("Folders/After")
        try FileManager.default.moveItem(at: original, to: moved)

        let resolved = try await store.access("data")
        #expect(path(resolved) == path(moved))
        #expect(FileManager.default.fileExists(atPath: resolved.appendingPathComponent("file.txt").path))
        #expect(await store.record(for: "data")?.path == path(moved))

        // The refreshed record was persisted.
        let reloaded = await f.store()
        #expect(await reloaded.record(for: "data")?.path == path(moved))
        #expect(path(try await reloaded.access("data")) == path(moved))
    }

    @Test("A deleted folder can't be resolved")
    func deletedFolder() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let doomed = try f.folder("Doomed")
        let store = await f.store()
        try await store.remember(doomed, role: .other, key: "doomed")
        try FileManager.default.removeItem(at: doomed)
        let reloaded = await f.store()
        let error = await #expect(throws: BookmarkError.self) { try await reloaded.access("doomed") }
        guard case .unresolvable(let reportedPath)? = error else { Issue.record("expected .unresolvable"); return }
        #expect(reportedPath == path(doomed))
    }

    @Test("A corrupted bookmarks file starts fresh without deleting it")
    func corruptWithoutBackup() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        try FileManager.default.createDirectory(at: f.storeDirectory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: f.storeDirectory.appendingPathComponent("bookmarks.json"))

        let store = await f.store()
        #expect(await store.recovery?.outcome == .startedFresh)
        #expect(await store.all.isEmpty)
        let corrupt = try FileManager.default.contentsOfDirectory(atPath: f.storeDirectory.appendingPathComponent("Corrupt").path)
        #expect(corrupt.count == 1)

        // The store keeps working afterwards.
        try await store.remember(try f.folder("New"), role: .other, key: "new")
        #expect(await f.store().record(for: "new") != nil)
    }

    @Test("A corrupted bookmarks file is restored from its backup")
    func corruptWithBackup() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let store = await f.store()
        try await store.remember(try f.folder("A"), role: .other, key: "a")
        try await store.remember(try f.folder("B"), role: .other, key: "b")    // backup holds only "a"
        try Data(repeating: 0, count: 64).write(to: f.storeDirectory.appendingPathComponent("bookmarks.json"))

        let recovered = await f.store()
        #expect(await recovered.recovery?.outcome == .restoredFromBackup)
        #expect(await recovered.all.map(\.id) == ["a"])
        let message = await recovered.recovery?.message
        #expect(message?.isEmpty == false)
    }

    @Test("A record with unusable bookmark data reports the folder as missing")
    func garbageBookmarkData() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let folder = try f.folder("Garbage")
        let record = BookmarkRecord(id: "g", role: .other, path: path(folder), data: Data("junk".utf8),
                                    created: Date(timeIntervalSince1970: 1_700_000_000))
        try FileManager.default.createDirectory(at: f.storeDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([record]).write(to: f.storeDirectory.appendingPathComponent("bookmarks.json"))

        let store = await f.store()
        #expect(await store.record(for: "g") == record)
        await #expect(throws: BookmarkError.self) { try await store.access("g") }
        #expect(await store.accessCovering(path: path(folder) + "/x") == nil)
    }

    @Test("stopAll ends access; later access resolves again")
    func stopAll() async throws {
        let f = Fixture(); defer { f.tmp.remove() }
        let folder = try f.folder("S")
        let store = await f.store()
        try await store.remember(folder, role: .other, key: "s")
        _ = try await store.access("s")
        await store.stopAll()
        #expect(path(try await store.access("s")) == path(folder))
    }
}
