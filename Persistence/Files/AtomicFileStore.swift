import Foundation
import os

/// Something noteworthy that happened while loading persisted state. Surfaced to the user
/// as a calm, non-destructive message; never silently swallowed.
public struct RecoveryEvent: Sendable, Hashable, Identifiable {
    public enum Outcome: String, Sendable, Hashable {
        /// The primary file was unreadable and the last-known-good backup was restored.
        case restoredFromBackup
        /// Both copies were unreadable; defaults were used. The corrupt files were preserved.
        case startedFresh
    }

    public var id: UUID = UUID()
    public var fileName: String
    public var outcome: Outcome
    /// Where the unreadable file was moved for diagnosis.
    public var preservedCopy: URL?
    public var date: Date

    public init(fileName: String, outcome: Outcome, preservedCopy: URL?, date: Date = Date()) {
        self.fileName = fileName; self.outcome = outcome; self.preservedCopy = preservedCopy; self.date = date
    }

    public var message: String {
        switch outcome {
        case .restoredFromBackup:
            String(localized: "Torrentia found a damaged “\(fileName)” and restored the most recent good copy. The damaged file was kept for diagnosis.")
        case .startedFresh:
            String(localized: "Torrentia couldn’t read “\(fileName)” or its backup, so it started with defaults for that data. Nothing was deleted: the unreadable files were moved aside for diagnosis.")
        }
    }
}

/// Crash-safe file persistence:
/// * writes go to a temporary file in the same directory, are `fsync`ed, then atomically
///   renamed over the destination;
/// * before replacing a file that validated successfully, it is kept as `<name>.bak`
///   (the last-known-good copy);
/// * on load, an invalid file is moved to `Corrupt/` and the backup is tried.
public struct AtomicFileStore: Sendable {
    public let directory: URL
    private static let log = Logger(subsystem: "com.macloving.torrentia", category: "persistence")

    public init(directory: URL) {
        self.directory = directory
    }

    public var corruptDirectory: URL { directory.appendingPathComponent("Corrupt", isDirectory: true) }

    public func url(for name: String) -> URL { directory.appendingPathComponent(name) }
    public func backupURL(for name: String) -> URL { directory.appendingPathComponent(name + ".bak") }

    public func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Atomically writes `data`. When `keepBackup` is true the previous file becomes the
    /// last-known-good backup, but only if it passes `validate` (so a corrupt file never
    /// replaces a good backup).
    public func write(_ data: Data, to name: String, keepBackup: Bool = true,
                      validate: ((Data) -> Bool)? = nil) throws {
        try ensureDirectory()
        let destination = url(for: name)
        let fm = FileManager.default

        if keepBackup, fm.fileExists(atPath: destination.path) {
            let existingIsGood: Bool
            if let validate {
                existingIsGood = (try? Data(contentsOf: destination)).map(validate) ?? false
            } else {
                existingIsGood = true
            }
            if existingIsGood {
                let backup = backupURL(for: name)
                // Copy (not move) so a crash between steps never leaves zero valid copies.
                let tmpBackup = directory.appendingPathComponent(".\(name).bak.tmp-\(UUID().uuidString)")
                try? fm.removeItem(at: tmpBackup)
                if (try? fm.copyItem(at: destination, to: tmpBackup)) != nil {
                    if rename(tmpBackup.path, backup.path) != 0 { try? fm.removeItem(at: tmpBackup) }
                }
            }
        }

        let temp = directory.appendingPathComponent(".\(name).tmp-\(UUID().uuidString)")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temp.path]) }
        var ok = true
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if n <= 0 { ok = false; break }
                offset += n
            }
        }
        if ok && fsync(fd) != 0 { ok = false }
        close(fd)
        guard ok, rename(temp.path, destination.path) == 0 else {
            try? fm.removeItem(at: temp)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    public struct LoadResult: Sendable {
        public var data: Data?
        public var recovery: RecoveryEvent?
    }

    /// Loads `name`, falling back to its backup. A file that fails `validate` is preserved in
    /// `Corrupt/` before the backup is tried. Returns nil data only when neither copy exists
    /// or both are invalid.
    public func load(_ name: String, validate: (Data) -> Bool) -> LoadResult {
        let primary = url(for: name)
        let backup = backupURL(for: name)
        let fm = FileManager.default

        if let data = try? Data(contentsOf: primary) {
            if validate(data) { return LoadResult(data: data, recovery: nil) }
            let preserved = preserveCorrupt(primary, name: name)
            Self.log.error("Primary \(name, privacy: .public) failed validation; trying backup")
            if let backupData = try? Data(contentsOf: backup), validate(backupData) {
                try? write(backupData, to: name, keepBackup: false)
                return LoadResult(data: backupData, recovery: RecoveryEvent(fileName: name, outcome: .restoredFromBackup, preservedCopy: preserved))
            }
            if fm.fileExists(atPath: backup.path) { _ = preserveCorrupt(backup, name: name + ".bak") }
            return LoadResult(data: nil, recovery: RecoveryEvent(fileName: name, outcome: .startedFresh, preservedCopy: preserved))
        }

        // Primary missing (e.g. crash between steps on an older build): try the backup quietly.
        if let backupData = try? Data(contentsOf: backup), validate(backupData) {
            try? write(backupData, to: name, keepBackup: false)
            return LoadResult(data: backupData, recovery: nil)
        }
        return LoadResult(data: nil, recovery: nil)
    }

    public func remove(_ name: String) {
        try? FileManager.default.removeItem(at: url(for: name))
        try? FileManager.default.removeItem(at: backupURL(for: name))
    }

    @discardableResult
    func preserveCorrupt(_ file: URL, name: String) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: corruptDirectory, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        var target = corruptDirectory.appendingPathComponent("\(name).\(stamp).corrupt")
        if fm.fileExists(atPath: target.path) {
            // A second failure within the same second must not overwrite (or fail to move) the first copy.
            target = corruptDirectory.appendingPathComponent("\(name).\(stamp)-\(UUID().uuidString.prefix(8)).corrupt")
        }
        do {
            try fm.moveItem(at: file, to: target)
            pruneCorrupt(keeping: 20)
            return target
        } catch {
            return nil
        }
    }

    /// Keeps the Corrupt folder bounded.
    func pruneCorrupt(keeping limit: Int) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: corruptDirectory, includingPropertiesForKeys: [.contentModificationDateKey]),
              items.count > limit else { return }
        let sorted = items.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for url in sorted.dropFirst(limit) { try? fm.removeItem(at: url) }
    }
}

/// Codable document persisted through `AtomicFileStore` as JSON, with backup and recovery.
public struct JSONDocument<Value: Codable & Sendable>: Sendable {
    public let store: AtomicFileStore
    public let name: String

    public init(store: AtomicFileStore, name: String) { self.store = store; self.name = name }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }
    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }

    public func load() -> (value: Value?, recovery: RecoveryEvent?) {
        let result = store.load(name) { (try? Self.decoder().decode(Value.self, from: $0)) != nil }
        return (result.data.flatMap { try? Self.decoder().decode(Value.self, from: $0) }, result.recovery)
    }

    public func save(_ value: Value) throws {
        let data = try Self.encoder().encode(value)
        try store.write(data, to: name) { (try? Self.decoder().decode(Value.self, from: $0)) != nil }
    }
}
