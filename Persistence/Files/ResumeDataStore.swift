import Foundation
import TorrentiaDomain

/// Stores libtorrent resume data (bencoded, including the info dictionary) — one file per
/// torrent named by its info hash — plus the session state (settings + DHT routing table).
///
/// Writes are serialised by the actor; every write is atomic with a last-known-good backup.
public actor ResumeDataStore {
    public let store: AtomicFileStore
    private var pendingWrites = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public static let sessionStateName = "session.state"

    public init(directory: URL) {
        store = AtomicFileStore(directory: directory)
    }

    /// Cheap structural check for a bencoded dictionary. libtorrent performs full validation
    /// when the data is parsed; this catches truncation and zero-filled files.
    public static func looksLikeBencodedDictionary(_ data: Data) -> Bool {
        guard data.count >= 2, data.first == UInt8(ascii: "d"), data.last == UInt8(ascii: "e") else { return false }
        return !data.prefix(64).allSatisfy { $0 == 0 }
    }

    private func fileName(for id: TorrentID) -> String { id.rawValue + ".resume" }

    public func save(_ data: Data, for id: TorrentID) throws {
        guard Self.looksLikeBencodedDictionary(data) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        pendingWrites += 1
        defer { finishWrite() }
        try store.write(data, to: fileName(for: id), validate: Self.looksLikeBencodedDictionary)
    }

    /// The last saved resume data for a torrent, if it's there and looks intact.
    public func load(_ id: TorrentID) -> Data? {
        guard let data = try? Data(contentsOf: store.url(for: fileName(for: id))), Self.looksLikeBencodedDictionary(data) else { return nil }
        return data
    }

    public func remove(_ id: TorrentID) {
        store.remove(fileName(for: id))
    }

    public struct Entry: Sendable {
        public var id: TorrentID
        public var data: Data
    }

    /// Loads every stored torrent. Damaged entries are recovered from backup or preserved.
    public func loadAll() -> (entries: [Entry], recoveries: [RecoveryEvent]) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: store.directory.path) else { return ([], []) }
        var ids = Set<TorrentID>()
        for name in names {
            let base: String
            if name.hasSuffix(".resume") { base = String(name.dropLast(".resume".count)) }
            else if name.hasSuffix(".resume.bak") { base = String(name.dropLast(".resume.bak".count)) }
            else { continue }
            if let id = TorrentID(base) { ids.insert(id) }
        }
        var entries: [Entry] = []
        var recoveries: [RecoveryEvent] = []
        for id in ids.sorted() {
            let result = store.load(fileName(for: id), validate: Self.looksLikeBencodedDictionary)
            if let recovery = result.recovery { recoveries.append(recovery) }
            if let data = result.data { entries.append(Entry(id: id, data: data)) }
        }
        return (entries, recoveries)
    }

    /// Called when libtorrent rejects a primary resume file that passed the structural
    /// check: preserves it and returns the backup, if the backup is different and plausible.
    public func recoverFromBackup(_ id: TorrentID) -> (data: Data?, recovery: RecoveryEvent) {
        let name = fileName(for: id)
        let preserved = store.preserveCorrupt(store.url(for: name), name: name)
        if let backup = try? Data(contentsOf: store.backupURL(for: name)), Self.looksLikeBencodedDictionary(backup) {
            try? store.write(backup, to: name, keepBackup: false)
            return (backup, RecoveryEvent(fileName: name, outcome: .restoredFromBackup, preservedCopy: preserved))
        }
        return (nil, RecoveryEvent(fileName: name, outcome: .startedFresh, preservedCopy: preserved))
    }

    // MARK: Session state

    public func saveSessionState(_ data: Data) throws {
        pendingWrites += 1
        defer { finishWrite() }
        try store.write(data, to: Self.sessionStateName, validate: Self.looksLikeBencodedDictionary)
    }

    public func loadSessionState() -> AtomicFileStore.LoadResult {
        store.load(Self.sessionStateName, validate: Self.looksLikeBencodedDictionary)
    }

    // MARK: Flushing

    /// Suspends until every write that started before this call has finished.
    public func waitForPendingWrites() async {
        if pendingWrites == 0 { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func finishWrite() {
        pendingWrites -= 1
        if pendingWrites == 0 {
            let w = waiters
            waiters.removeAll()
            w.forEach { $0.resume() }
        }
    }
}
