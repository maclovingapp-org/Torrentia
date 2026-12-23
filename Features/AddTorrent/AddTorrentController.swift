import AppKit
import Foundation
import Observation
import TorrentiaDomain
import TorrentiaEngine
import TorrentiaPersistence
import TorrentiaRemote

/// Everything the Add Torrent sheet edits before a torrent is added.
@MainActor @Observable
final class AddTorrentDraft: Identifiable {
    enum Source: Equatable {
        case file(Data, displayName: String)
        case magnet(MagnetLink)
    }

    let id = UUID()
    let source: Source
    let metadata: TorrentMetadata?
    let report: SecurityReport?
    var name: String
    var destination: URL
    var startMode: AddTorrentOptions.StartMode
    var labelIDs: [UUID] = []
    var groupID: UUID?
    var rememberDestinationForLabel = false
    var priorities: [FilePriority]
    var extraTrackers: [String] = []
    var sourceDescription: String
    /// The .torrent file this came from, if the user opened one (trashed after adding when
    /// that setting is on).
    var sourceFileURL: URL?

    // Destination facts, refreshed when the destination changes.
    private(set) var freeBytes: Int64?
    private(set) var volumeName: String?
    private(set) var fileSystem: String?
    private(set) var existingPaths: Set<String> = []
    private(set) var destinationWritable = true

    init(source: Source, metadata: TorrentMetadata?, report: SecurityReport?, destination: URL,
         startMode: AddTorrentOptions.StartMode, sourceDescription: String) {
        self.source = source
        self.metadata = metadata
        self.report = report
        self.destination = destination
        self.startMode = startMode
        self.sourceDescription = sourceDescription
        switch source {
        case .file(_, let displayName): name = metadata?.name ?? displayName
        case .magnet(let m): name = m.displayName ?? m.infoHashes.id?.short ?? String(localized: "Magnet link")
        }
        priorities = metadata?.files.map { $0.attributes.contains(.padFile) ? .skip : .normal } ?? []
    }

    var infoHashes: InfoHashes {
        switch source {
        case .file: metadata?.infoHashes ?? InfoHashes(v1: nil, v2: nil)
        case .magnet(let m): m.infoHashes
        }
    }

    var selectedBytes: Int64 {
        guard let metadata else { return 0 }
        return zip(metadata.files, priorities).reduce(0) { $0 + ($1.1.isWanted && !$1.0.attributes.contains(.padFile) ? $1.0.size : 0) }
    }

    var selectedFileCount: Int {
        guard let metadata else { return 0 }
        return zip(metadata.files, priorities).filter { $0.1.isWanted && !$0.0.attributes.contains(.padFile) }.count
    }

    /// Bytes missing on the destination volume (keeping a 1 GB reserve), or nil if it fits.
    var spaceShortfall: Int64? {
        guard let freeBytes, metadata != nil else { return nil }
        return DiskPressurePolicy.shortfall(required: selectedBytes, freeBytes: freeBytes, reserve: 1_073_741_824)
    }

    var canAdd: Bool { destinationWritable && (metadata == nil || selectedFileCount > 0) }

    func refreshDestinationFacts() {
        let url = destination
        let relative = metadata?.visibleFiles.map(\.path) ?? []
        Task.detached(priority: .userInitiated) {
            let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeLocalizedNameKey,
                                                           .volumeLocalizedFormatDescriptionKey])
            let fm = FileManager.default
            var existing = Set<String>()
            for path in relative.prefix(5_000) where fm.fileExists(atPath: url.appendingPathComponent(path).path) {
                existing.insert(path)
            }
            let writable = fm.isWritableFile(atPath: url.path)
            await MainActor.run {
                // A slower check for a folder chosen earlier must not overwrite the current one's.
                guard self.destination == url else { return }
                self.freeBytes = values?.volumeAvailableCapacityForImportantUsage
                self.volumeName = values?.volumeLocalizedName
                self.fileSystem = values?.volumeLocalizedFormatDescription
                self.existingPaths = existing
                self.destinationWritable = writable
            }
        }
    }

    func setAll(_ priority: FilePriority) {
        guard let metadata else { return }
        priorities = metadata.files.map { $0.attributes.contains(.padFile) ? .skip : priority }
    }
}

/// Parses, validates and queues torrents for adding from every entry point: open panel,
/// drag and drop, Finder/Dock, magnet links, URLs, Services, watched folders, RSS and Remote.
@MainActor
final class AddTorrentController {
    unowned let app: AppModel
    private(set) var drafts: [AddTorrentDraft] = []
    var currentDraft: AddTorrentDraft? { drafts.first }

    static let maximumTorrentBytes = 64 * 1024 * 1024
    static let maximumURLDownloadBytes: Int64 = 20 * 1024 * 1024

    init(app: AppModel) { self.app = app }

    enum Origin {
        case user, finder, rss(feedName: String, options: RSSAddOptions), remote, watchedFolder

        var showsSheet: Bool {
            if case .user = self { return true }
            if case .finder = self { return true }
            return false
        }
        var description: String {
            switch self {
            case .user: String(localized: "Added by you")
            case .finder: String(localized: "Opened from Finder")
            case .rss(let name, _): String(localized: "RSS: \(name)")
            case .remote: String(localized: "Remote Access")
            case .watchedFolder: String(localized: "Watched folder")
            }
        }
    }

    struct RSSAddOptions {
        var destinationBookmark: String?
        var labelIDs: [UUID]
        var groupID: UUID?
        var startMode: AddTorrentOptions.StartMode
    }

    // MARK: Entry points

    func open(fileURLs urls: [URL], origin: Origin = .user) {
        for url in urls where url.pathExtension.lowercased() == "torrent" {
            let accessing = url.startAccessingSecurityScopedResource()
            let data = try? Data(contentsOf: url, options: .mappedIfSafe)
            if accessing { url.stopAccessingSecurityScopedResource() }
            guard let data, data.count <= Self.maximumTorrentBytes else {
                importFailed(String(localized: "“\(url.lastPathComponent)” couldn’t be read."), detail: url.lastPathComponent)
                continue
            }
            addTorrentData(data, displayName: url.deletingPathExtension().lastPathComponent, origin: origin,
                           sourceFileURL: { if case .watchedFolder = origin { return nil } else { return url } }())
        }
    }

    /// Handles pasted/dropped text or a magnet URL opened by the system.
    func open(text: String, origin: Origin = .user) {
        let inputs = TorrentInput.extractAll(from: text)
        if inputs.isEmpty {
            importFailed(String(localized: "That doesn’t look like a magnet link or torrent URL."), detail: "unrecognised input")
        }
        for input in inputs {
            switch input {
            case .magnet(let magnet): addMagnet(magnet, origin: origin)
            case .remoteTorrent(let url): fetch(url, origin: origin)
            case .localFile(let url): open(fileURLs: [url], origin: origin)
            }
        }
    }

    func addTorrentData(_ data: Data, displayName: String, origin: Origin, sourceFileURL: URL? = nil) {
        Task {
            do {
                let metadata = try await Task.detached(priority: .userInitiated) { try TorrentInspection.parse(torrentData: data) }.value
                if let existing = duplicate(of: metadata.infoHashes) { reportDuplicate(existing, name: metadata.name); return }
                let report = app.settings.inspectBeforeAdding ? SecurityInspector.inspect(files: metadata.files) : nil
                await present(.file(data, displayName: displayName), metadata: metadata, report: report, origin: origin,
                              sourceFileURL: sourceFileURL)
            } catch {
                importFailed(String(localized: "“\(displayName)” isn’t a valid torrent file."), detail: error.localizedDescription)
            }
        }
    }

    func addMagnet(_ magnet: MagnetLink, origin: Origin) {
        if let existing = duplicate(of: magnet.infoHashes) {
            reportDuplicate(existing, name: magnet.displayName ?? existing.short)
            return
        }
        Task { await present(.magnet(magnet), metadata: nil, report: nil, origin: origin) }
    }

    /// Downloads a .torrent over HTTPS (never plain HTTP, except loopback test fixtures).
    func fetch(_ url: URL, origin: Origin) {
        let redacted = Redactor().redact(url: url)
        guard url.scheme?.lowercased() == "https" || (app.environment.allowLocalFixtures && ["127.0.0.1", "localhost"].contains(url.host() ?? "")) else {
            importFailed(String(localized: "Torrent links must use HTTPS. Torrentia doesn’t download torrents over unencrypted connections."), detail: redacted)
            return
        }
        Task {
            do {
                let data = try await downloadTorrent(url)
                let name = url.deletingPathExtension().lastPathComponent
                addTorrentData(data, displayName: name.isEmpty ? (url.host() ?? "torrent") : name, origin: origin)
            } catch {
                importFailed(String(localized: "The torrent couldn’t be downloaded from \(url.host() ?? "the server")."),
                             detail: "\(redacted): \(error.localizedDescription)")
            }
        }
    }

    /// Downloads a .torrent over HTTPS (or a loopback test fixture), with a size limit.
    func downloadTorrent(_ url: URL) async throws -> Data {
        guard url.scheme?.lowercased() == "https" || (app.environment.allowLocalFixtures && ["127.0.0.1", "localhost"].contains(url.host() ?? "")) else {
            throw RemoteActionError(String(localized: "Torrent links must use HTTPS. Torrentia doesn’t download torrents over unencrypted connections."))
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/x-bittorrent, */*;q=0.5", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        if response.expectedContentLength > Self.maximumURLDownloadBytes { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > Self.maximumURLDownloadBytes { throw URLError(.dataLengthExceedsMaximum) }
        }
        return data
    }

    // MARK: Drafts

    private func present(_ source: AddTorrentDraft.Source, metadata: TorrentMetadata?, report: SecurityReport?, origin: Origin,
                         sourceFileURL: URL? = nil) async {
        let destination = await destination(for: origin)
        // Content the Security Center flags defaults to "Add paused" so the user decides first.
        let start: AddTorrentOptions.StartMode = (app.settings.startTorrentsPaused || report?.hasWarnings == true) ? .paused : .start
        let draft = AddTorrentDraft(source: source, metadata: metadata, report: report, destination: destination,
                                    startMode: start, sourceDescription: origin.description)
        draft.sourceFileURL = sourceFileURL
        if case .rss(_, let options) = origin {
            draft.labelIDs = options.labelIDs
            draft.groupID = options.groupID
            draft.startMode = options.startMode
        }
        if draft.labelIDs.isEmpty, let label = autoLabel(name: draft.name, source: source, metadata: metadata) {
            draft.labelIDs = [label]
            if case .rss(_, let options) = origin, options.destinationBookmark != nil {
                // An RSS rule's own folder wins.
            } else if let folder = await self.destination(forLabel: label) {
                draft.destination = folder
            }
        }
        let wantsSheet: Bool = {
            guard origin.showsSheet else { return false }
            if case .magnet = source { return app.settings.showAddSheetForMagnets }
            if report?.hasWarnings ?? false { return true }
            guard app.settings.showAddSheetForFiles else { return false }
            return !app.settings.showAddSheetOnlyForMultipleFiles || (metadata?.files.filter { !$0.attributes.contains(.padFile) }.count ?? 0) > 1
        }()
        if wantsSheet {
            draft.refreshDestinationFacts()
            drafts.append(draft)
            if app.presentedSheet == nil { app.presentedSheet = .addTorrent(draft.id) }
        } else {
            // Unattended additions never auto-start content the Security Center flagged.
            if report?.hasWarnings == true { draft.startMode = .paused }
            commit(draft)
        }
    }

    /// The label an automatic-label rule gives a new torrent, if any.
    func autoLabel(name: String, source: AddTorrentDraft.Source, metadata: TorrentMetadata?) -> UUID? {
        let rules = app.settings.autoLabelRules
        guard !rules.isEmpty else { return nil }
        let trackers: [String]
        switch source {
        case .file: trackers = metadata?.trackers.map(\.url) ?? []
        case .magnet(let m): trackers = m.trackers
        }
        let subject = AutoLabelRule.Subject(name: name, trackers: trackers, files: metadata?.files.map(\.path) ?? [])
        return AutoLabelRule.label(for: subject, rules: rules, knownLabels: Set(app.settings.labels.map(\.id)))
    }

    private func destination(for origin: Origin) async -> URL {
        if case .rss(_, let options) = origin, let key = options.destinationBookmark, let url = try? await app.bookmarks.access(key) {
            return url
        }
        return URL(fileURLWithPath: app.downloadFolderPath ?? app.environment.fallbackDownloadsDirectory.path)
    }

    /// Destination remembered for a label, if any.
    func destination(forLabel label: UUID) async -> URL? {
        guard let key = app.settings.labelDestinations[label] else { return nil }
        return try? await app.bookmarks.access(key)
    }

    func cancel(_ draft: AddTorrentDraft) {
        drafts.removeAll { $0.id == draft.id }
        advance()
    }

    func commit(_ draft: AddTorrentDraft) {
        drafts.removeAll { $0.id == draft.id }
        advance()
        let name = draft.name
        Task {
            do {
                let id = try await add(draft)
                app.store.selection = [id]
            } catch EngineError.duplicate(let existing) {
                reportDuplicate(existing, name: name)
            } catch {
                importFailed(String(localized: "“\(name)” couldn’t be added."), detail: error.localizedDescription)
            }
        }
    }

    /// Adds a draft to the engine and records everything about it. Returns the new torrent.
    func add(_ draft: AddTorrentDraft) async throws -> TorrentID {
        // Unfinished downloads go to the unfinished folder, unless some of the files are already
        // at the destination (then the data is checked where it is).
        let incomplete = draft.existingPaths.isEmpty ? app.incompleteFolderPath : nil
        var options = AddTorrentOptions(savePath: incomplete ?? draft.destination.path)
        options.startMode = draft.startMode
        options.labelIDs = draft.labelIDs
        options.groupID = draft.groupID
        options.sourceDescription = draft.sourceDescription
        if draft.metadata != nil, draft.priorities.contains(where: { $0 != .normal }) { options.filePriorities = draft.priorities }
        let isPrivate = draft.metadata?.isPrivate ?? false
        options.extraTrackers = draft.extraTrackers + (isPrivate ? [] : app.settings.engine.defaultTrackers)

        let source: AddSource
        switch draft.source {
        case .file(let data, _): source = .torrentFile(data)
        case .magnet(let m): source = .magnet(m.uri)
        }
        let name = draft.name
        await app.bookmarks.accessCovering(path: draft.destination.path)
        if let incomplete { await app.bookmarks.accessCovering(path: incomplete) }
        let id = try await app.engine.add(source, options: options)
        app.updateMetadata([id]) { meta in
            meta.labelIDs = draft.labelIDs
            meta.groupID = draft.groupID
            meta.sourceDescription = draft.sourceDescription
            if incomplete != nil { meta.finalSavePath = draft.destination.path }
        }
        if app.settings.trashTorrentFileAfterAdding, let sourceFile = draft.sourceFileURL { trashSourceFile(sourceFile) }
        app.statistics.torrentAdded()
        if draft.rememberDestinationForLabel, let label = draft.labelIDs.first,
           let record = try? await app.bookmarks.remember(draft.destination, role: .downloadFolder) {
            app.settings.labelDestinations[label] = record.id
        }
        await app.library.audit(AuditEntry(category: .importing, event: "added", detail: "\(name) — \(draft.sourceDescription)", succeeded: true))
        app.automation.torrentAdded(id)
        return id
    }

    /// Adds a torrent for a remote client (Transmission protocol or the browser remote) and
    /// returns it at once, never showing a sheet. A torrent already in the library is
    /// reported as a duplicate rather than added twice.
    func addFromRemote(_ request: RemoteAddRequest) async throws -> RemoteAddResult {
        var data: Data?
        var magnet: MagnetLink?
        switch request.source {
        case .magnet(let text):
            do { magnet = try MagnetLink(parsing: text) } catch { throw RemoteActionError(String(localized: "That magnet link isn’t valid.")) }
        case .torrentFile(let d): data = d
        case .url(let url): data = try await downloadTorrent(url)
        }
        let metadata = try data.map { d in
            do { return try TorrentInspection.parse(torrentData: d) } catch { throw RemoteActionError(String(localized: "That isn’t a valid torrent file.")) }
        }
        let hashes = metadata?.infoHashes ?? magnet?.infoHashes ?? InfoHashes(v1: nil, v2: nil)
        if let existing = duplicate(of: hashes) { return RemoteAddResult(id: existing, name: app.name(of: existing), isDuplicate: true) }

        var destination = await destination(for: .remote)
        var chosenFolder = false
        if let folder = request.downloadFolder {
            guard await app.bookmarks.accessCovering(path: folder) != nil else {
                throw RemoteActionError(String(localized: "Torrentia can’t use that folder. Choose it on the Mac first."))
            }
            destination = URL(fileURLWithPath: folder)
            chosenFolder = true
        }
        let report = app.settings.inspectBeforeAdding ? metadata.map { SecurityInspector.inspect(files: $0.files) } : nil
        let source: AddTorrentDraft.Source = data.map { .file($0, displayName: metadata?.name ?? "Remote upload") } ?? .magnet(magnet!)
        let paused = request.paused ?? app.settings.startTorrentsPaused
        let draft = AddTorrentDraft(source: source, metadata: metadata, report: report, destination: destination,
                                    startMode: paused || report?.hasWarnings == true ? .paused : (request.sequential ? .sequential : .start),
                                    sourceDescription: Origin.remote.description)
        draft.labelIDs = labelIDs(named: request.labels)
        if draft.labelIDs.isEmpty, let label = autoLabel(name: draft.name, source: source, metadata: metadata) {
            draft.labelIDs = [label]
            if !chosenFolder, let folder = await self.destination(forLabel: label) { draft.destination = folder }
        }
        for (index, priority) in request.filePriorities where index >= 0 && index < draft.priorities.count {
            draft.priorities[index] = priority
        }
        draft.refreshDestinationFacts()
        do {
            let id = try await add(draft)
            if request.sequential && paused { app.setSequential(true, [id]) }
            return RemoteAddResult(id: id, name: draft.name, isDuplicate: false)
        } catch EngineError.duplicate(let existing) {
            return RemoteAddResult(id: existing, name: app.name(of: existing), isDuplicate: true)
        }
    }

    /// Label ids for names, creating labels that don't exist yet.
    private func labelIDs(named names: [String]) -> [UUID] {
        var ids: [UUID] = []
        for raw in names.prefix(20) {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 60 else { continue }
            if let existing = app.settings.labels.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                ids.append(existing.id)
            } else {
                let label = TorrentLabel(name: name)
                app.settings.labels.append(label)
                ids.append(label.id)
            }
        }
        return ids
    }

    /// Moves an opened .torrent file to the Trash, quietly: failing leaves the file where it was.
    private func trashSourceFile(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    private func advance() {
        if let next = drafts.first { app.presentedSheet = .addTorrent(next.id) }
        else if case .addTorrent = app.presentedSheet { app.presentedSheet = nil }
    }

    func draft(_ id: AddTorrentDraft.ID) -> AddTorrentDraft? { drafts.first { $0.id == id } }
    var nextDraftID: AddTorrentDraft.ID? { drafts.first?.id }

    // MARK: Duplicates and errors

    func duplicate(of hashes: InfoHashes) -> TorrentID? {
        if let id = hashes.id, app.store.rows[id] != nil { return id }
        return app.store.rows.values.first { $0.snapshot.infoHashes.overlaps(hashes) }?.id
    }

    private func reportDuplicate(_ id: TorrentID, name: String) {
        app.showBanner(Banner(id: "duplicate-\(id.rawValue)", kind: .info, title: String(localized: "Already in your library"),
                              message: String(localized: "“\(name)” is already in Torrentia, so it wasn’t added again."),
                              actions: [Banner.Action(title: String(localized: "Show"), id: "select:\(id.rawValue)")]))
    }

    /// Records a failed import in the audit log (redacted) and tells the user calmly.
    func importFailed(_ message: String, detail: String) {
        let redacted = Redactor().redact(detail)
        Task { await app.library.audit(AuditEntry(category: .importing, event: "import-failed", detail: redacted, succeeded: false)) }
        Task { await app.log.append("import", "\(message) (\(redacted))") }
        app.showBanner(Banner(id: "import-\(UUID().uuidString)", kind: .error, title: String(localized: "Couldn’t add torrent"), message: message))
    }
}
