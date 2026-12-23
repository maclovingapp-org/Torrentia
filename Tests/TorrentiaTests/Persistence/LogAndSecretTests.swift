import Foundation
import Testing
@testable import TorrentiaDomain
@testable import TorrentiaPersistence

@Suite("Bounded diagnostics log")
struct BoundedLogTests {
    private func size(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    @Test("Messages are redacted before they reach disk")
    func redaction() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let log = BoundedLog(directory: tmp.url, redactor: Redactor(homeDirectory: "/Users/tester", maskIPAddresses: true))
        await log.append("net", "announce https://t.example/a?passkey=SECRET123 from 10.1.2.3 saved to /Users/tester/Downloads",
                         date: Date(timeIntervalSince1970: 0))
        let text = await log.contents()
        #expect(text.hasPrefix("1970-01-01T00:00:00Z [net] announce https://t.example/a?passkey="))
        #expect(!text.contains("SECRET123"))
        #expect(text.contains("10.1.x.x"))
        #expect(text.contains("~/Downloads"))
        #expect(!text.contains("/Users/tester"))
        await log.close()

        // What's on disk is the redacted text too.
        let onDisk = try String(contentsOf: tmp.child("torrentia.log"), encoding: .utf8)
        #expect(!onDisk.contains("SECRET123"))
        let attributes = try FileManager.default.attributesOfItem(atPath: tmp.child("torrentia.log").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test("Entries are buffered until flushed, then kept in order")
    func buffering() async {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let log = BoundedLog(directory: tmp.url)
        for i in 0..<5 { await log.append("c", "line \(i)") }
        #expect(!FileManager.default.fileExists(atPath: tmp.child("torrentia.log").path))
        await log.flush()
        let lines = await log.contents().split(separator: "\n")
        #expect(lines.count == 5)
        #expect(lines.last?.hasSuffix("line 4") == true)
        await log.close()
    }

    @Test("Rotation keeps total size within 2 × maxBytes")
    func rotation() async throws {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let maxBytes = 2_000
        let log = BoundedLog(directory: tmp.url, maxBytes: maxBytes)
        for i in 0..<600 {
            await log.append("rotate", "message number \(i) with some padding text")
            let total = size(tmp.child("torrentia.log")) + size(tmp.child("torrentia.1.log"))
            #expect(total <= 2 * maxBytes)
        }
        await log.flush()
        #expect(FileManager.default.fileExists(atPath: tmp.child("torrentia.1.log").path))
        #expect(size(tmp.child("torrentia.log")) <= maxBytes)
        #expect(size(tmp.child("torrentia.1.log")) <= maxBytes)

        // Older file first, newest line last, oldest lines gone.
        let text = await log.contents()
        #expect(text.hasSuffix("message number 599 with some padding text\n"))
        #expect(!text.contains("message number 0 with"))
        let numbers = text.split(separator: "\n").compactMap { line in
            line.split(separator: " ").dropFirst(4).first.flatMap { Int($0) }
        }
        #expect(numbers == numbers.sorted())
        await log.close()
    }

    @Test("Closing and appending again reopens the same file")
    func reopen() async {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let first = BoundedLog(directory: tmp.url)
        await first.append("a", "before close")
        await first.close()
        await first.append("a", "after close")
        await first.close()

        let second = BoundedLog(directory: tmp.url)
        await second.append("b", "second instance")
        let text = await second.contents()
        #expect(text.contains("before close"))
        #expect(text.contains("after close"))
        #expect(text.contains("second instance"))
        await second.close()
    }

    @Test("An empty log has no contents")
    func empty() async {
        let tmp = TemporaryDirectory(); defer { tmp.remove() }
        let log = BoundedLog(directory: tmp.url)
        #expect(await log.contents().isEmpty)
        await log.close()
    }
}

@Suite("In-memory secret store")
struct InMemorySecretStoreTests {
    @Test("Set, get, overwrite and remove")
    func basics() throws {
        let store = InMemorySecretStore()
        #expect(try store.get("proxy") == nil)
        try store.set(Data("one".utf8), for: "proxy")
        #expect(try store.get("proxy") == Data("one".utf8))
        try store.set(Data("two".utf8), for: "proxy")
        #expect(try store.get("proxy") == Data("two".utf8))
        try store.set(Data(), for: "empty")
        #expect(try store.get("empty") == Data())
        try store.remove("proxy")
        #expect(try store.get("proxy") == nil)
        try store.remove("never-set")
        #expect(try store.get("empty") == Data())
    }

    @Test("Accounts are independent, and instances don't share state")
    func isolation() throws {
        let a = InMemorySecretStore(), b = InMemorySecretStore()
        try a.set(Data("x".utf8), for: "account")
        #expect(try b.get("account") == nil)
        try a.set(Data("y".utf8), for: "Account")
        #expect(try a.get("account") == Data("x".utf8))
    }

    @Test("Concurrent use is safe")
    func concurrency() async throws {
        let store = InMemorySecretStore()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<200 {
                group.addTask {
                    try? store.set(Data("\(i)".utf8), for: "k\(i % 10)")
                    _ = try? store.get("k\(i % 7)")
                    if i % 13 == 0 { try? store.remove("k\(i % 10)") }
                }
            }
        }
        for i in 0..<10 {
            if let value = try store.get("k\(i)") { #expect(Int(String(decoding: value, as: UTF8.self)).map { $0 % 10 } == i) }
        }
    }

    @Test("Usable through the SecretStore protocol")
    func existential() throws {
        let store: any SecretStore = InMemorySecretStore()
        try store.set(Data([0, 1, 2]), for: "binary")
        #expect(try store.get("binary") == Data([0, 1, 2]))
        #expect(SecretStoreError.interactionRequired.errorDescription?.isEmpty == false)
    }
}
