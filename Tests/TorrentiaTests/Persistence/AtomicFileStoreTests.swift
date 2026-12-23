import Foundation
import Testing
@testable import TorrentiaPersistence

@Suite("Atomic file store and recovery")
struct AtomicFileStoreTests {
    /// Treats data as valid when it starts with "OK".
    private static func isValid(_ data: Data) -> Bool { data.starts(with: Data("OK".utf8)) }

    private func contents(of url: URL) -> String? {
        (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    private func corruptFiles(_ store: AtomicFileStore) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: store.corruptDirectory, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    @Test("Write then load returns the data without recovery")
    func roundTrip() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.child("nested/state"))
        try store.write(Data("OK hello".utf8), to: "state.json")
        let result = store.load("state.json", validate: Self.isValid)
        #expect(result.data == Data("OK hello".utf8))
        #expect(result.recovery == nil)
    }

    @Test("Files are private to the user")
    func permissions() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        try store.write(Data("OK".utf8), to: "a")
        let attributes = try FileManager.default.attributesOfItem(atPath: store.url(for: "a").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test("The previous good file becomes the backup")
    func backup() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        try store.write(Data("OK 1".utf8), to: "a", validate: Self.isValid)
        #expect(!FileManager.default.fileExists(atPath: store.backupURL(for: "a").path))
        try store.write(Data("OK 2".utf8), to: "a", validate: Self.isValid)
        #expect(contents(of: store.backupURL(for: "a")) == "OK 1")
        try store.write(Data("OK 3".utf8), to: "a", validate: Self.isValid)
        #expect(contents(of: store.backupURL(for: "a")) == "OK 2")
        #expect(contents(of: store.url(for: "a")) == "OK 3")
    }

    @Test("keepBackup: false leaves the backup alone")
    func noBackup() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        try store.write(Data("OK 1".utf8), to: "a")
        try store.write(Data("OK 2".utf8), to: "a", keepBackup: false)
        #expect(!FileManager.default.fileExists(atPath: store.backupURL(for: "a").path))
    }

    @Test("A corrupt file never replaces a good backup")
    func corruptNeverBecomesBackup() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        try store.write(Data("OK 1".utf8), to: "a", validate: Self.isValid)
        try store.write(Data("OK 2".utf8), to: "a", validate: Self.isValid)     // backup = OK 1
        try Data("garbage".utf8).write(to: store.url(for: "a"))                  // simulate damage
        try store.write(Data("OK 3".utf8), to: "a", validate: Self.isValid)
        #expect(contents(of: store.backupURL(for: "a")) == "OK 1")
        #expect(contents(of: store.url(for: "a")) == "OK 3")
    }

    @Test("A corrupt primary is moved to Corrupt/ and the backup restored")
    func restoreFromBackup() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        try store.write(Data("OK good".utf8), to: "a", validate: Self.isValid)
        try store.write(Data("OK newer".utf8), to: "a", validate: Self.isValid)  // backup = OK good
        try Data("garbage-1".utf8).write(to: store.url(for: "a"))

        let result = store.load("a", validate: Self.isValid)
        #expect(result.data == Data("OK good".utf8))
        let recovery = try #require(result.recovery)
        #expect(recovery.outcome == .restoredFromBackup)
        #expect(recovery.fileName == "a")
        #expect(!recovery.message.isEmpty)
        let preserved = try #require(recovery.preservedCopy)
        #expect(preserved.deletingLastPathComponent().lastPathComponent == "Corrupt")
        #expect(contents(of: preserved) == "garbage-1")
        // The primary is rewritten from the backup and loads cleanly next time.
        #expect(contents(of: store.url(for: "a")) == "OK good")
        #expect(store.load("a", validate: Self.isValid).recovery == nil)
    }

    @Test("When both copies are corrupt, start fresh and delete nothing")
    func bothCorrupt() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        try store.ensureDirectory()
        try Data("bad primary".utf8).write(to: store.url(for: "a"))
        try Data("bad backup".utf8).write(to: store.backupURL(for: "a"))

        let result = store.load("a", validate: Self.isValid)
        #expect(result.data == nil)
        #expect(result.recovery?.outcome == .startedFresh)
        #expect(result.recovery?.preservedCopy != nil)
        let preserved = Set(corruptFiles(store).compactMap(contents(of:)))
        #expect(preserved == ["bad primary", "bad backup"])
        #expect(!FileManager.default.fileExists(atPath: store.url(for: "a").path))
    }

    @Test("A missing primary is quietly restored from its backup")
    func missingPrimary() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        try store.ensureDirectory()
        try Data("OK backup".utf8).write(to: store.backupURL(for: "a"))

        let result = store.load("a", validate: Self.isValid)
        #expect(result.data == Data("OK backup".utf8))
        #expect(result.recovery == nil)
        #expect(contents(of: store.url(for: "a")) == "OK backup")
    }

    @Test("Nothing stored: no data, no recovery; invalid backup alone is ignored")
    func nothingStored() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        #expect(store.load("missing", validate: Self.isValid).data == nil)
        #expect(store.load("missing", validate: Self.isValid).recovery == nil)

        try store.ensureDirectory()
        try Data("bad".utf8).write(to: store.backupURL(for: "b"))
        let result = store.load("b", validate: Self.isValid)
        #expect(result.data == nil)
        #expect(result.recovery == nil)
        #expect(FileManager.default.fileExists(atPath: store.backupURL(for: "b").path))
    }

    @Test("Writes leave no temporary files behind")
    func noTemporaryFiles() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        for i in 0..<20 { try store.write(Data("OK \(i)".utf8), to: "file-\(i % 3)", validate: Self.isValid) }
        let names = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
        #expect(!names.contains { $0.contains(".tmp-") })
        #expect(Set(names) == ["file-0", "file-1", "file-2", "file-0.bak", "file-1.bak", "file-2.bak"])
    }

    @Test("Two corruptions in quick succession are both preserved")
    func repeatedCorruption() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        try store.write(Data("OK 1".utf8), to: "a", validate: Self.isValid)
        try store.write(Data("OK 2".utf8), to: "a", validate: Self.isValid)
        try Data("first damage".utf8).write(to: store.url(for: "a"))
        #expect(store.load("a", validate: Self.isValid).recovery?.outcome == .restoredFromBackup)
        try Data("second damage".utf8).write(to: store.url(for: "a"))
        let second = store.load("a", validate: Self.isValid)
        #expect(second.recovery?.outcome == .restoredFromBackup)
        #expect(second.recovery?.preservedCopy != nil)
        #expect(Set(corruptFiles(store).compactMap(contents(of:))) == ["first damage", "second damage"])
    }

    @Test("The Corrupt folder is pruned to the 20 newest files")
    func pruning() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        try store.ensureDirectory()
        for i in 0..<25 {
            try Data("bad \(i)".utf8).write(to: store.url(for: "f\(i)"))
            _ = store.load("f\(i)", validate: Self.isValid)
        }
        #expect(corruptFiles(store).count == 20)
    }

    @Test("remove() deletes the file and its backup")
    func remove() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let store = AtomicFileStore(directory: tmp.url)
        try store.write(Data("OK 1".utf8), to: "a")
        try store.write(Data("OK 2".utf8), to: "a")
        store.remove("a")
        #expect(!FileManager.default.fileExists(atPath: store.url(for: "a").path))
        #expect(!FileManager.default.fileExists(atPath: store.backupURL(for: "a").path))
        store.remove("never-existed")
    }

    @Test("Writing into an unwritable location throws")
    func unwritable() {
        let store = AtomicFileStore(directory: URL(fileURLWithPath: "/System/torrentia-tests-\(UUID().uuidString)"))
        #expect(throws: (any Error).self) { try store.write(Data("OK".utf8), to: "a") }
    }
}

@Suite("JSON documents")
struct JSONDocumentTests {
    struct Settings: Codable, Sendable, Equatable {
        var name: String
        var count: Int
        var date: Date
    }

    private let sample = Settings(name: "Torrentia", count: 3, date: Date(timeIntervalSince1970: 1_700_000_000))

    @Test("Save and load round-trip, including dates")
    func roundTrip() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let document = JSONDocument<Settings>(store: AtomicFileStore(directory: tmp.url), name: "settings.json")
        #expect(document.load().value == nil)
        #expect(document.load().recovery == nil)
        try document.save(sample)
        let loaded = document.load()
        #expect(loaded.value == sample)
        #expect(loaded.recovery == nil)
        let text = try String(contentsOf: tmp.child("settings.json"), encoding: .utf8)
        #expect(text.contains("2023-11-14T22:13:20Z"))
    }

    @Test("A damaged document is restored from the previous save")
    func recovery() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let document = JSONDocument<Settings>(store: AtomicFileStore(directory: tmp.url), name: "settings.json")
        try document.save(sample)
        var newer = sample; newer.count = 4
        try document.save(newer)
        try Data("{ truncated".utf8).write(to: tmp.child("settings.json"))

        let loaded = document.load()
        #expect(loaded.value == sample)
        #expect(loaded.recovery?.outcome == .restoredFromBackup)
    }

    @Test("Valid JSON of the wrong shape counts as damage")
    func wrongShape() throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let document = JSONDocument<Settings>(store: AtomicFileStore(directory: tmp.url), name: "settings.json")
        try Data(#"{"unrelated": true}"#.utf8).write(to: tmp.child("settings.json"))
        let loaded = document.load()
        #expect(loaded.value == nil)
        #expect(loaded.recovery?.outcome == .startedFresh)
        // Saving afterwards works and doesn't adopt the damaged file as a backup.
        try document.save(sample)
        #expect(document.load().value == sample)
    }
}
