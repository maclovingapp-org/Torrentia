import AppKit
import Foundation
import Observation
import os
import TorrentiaDomain
import TorrentiaEngine
import TorrentiaPersistence
import TorrentiaRemote

/// A calm, non-modal message shown above the torrent list.
struct Banner: Identifiable, Equatable {
    enum Kind: Equatable { case info, warning, error, success }
    struct Action: Equatable {
        var title: String
        var id: String
    }
    var id: String
    var kind: Kind
    var title: String
    var message: String
    var actions: [Action] = []
}

/// Lifecycle phase of the engine, for loading and error states.
enum EnginePhase: Equatable {
    case starting
    case running
    case failed(String)
    case stopping
}

/// Top-level application state and orchestration. Lives on the main actor; all heavy work
/// (engine, database, parsing, hashing, networking) happens in other isolation domains.
@MainActor @Observable
final class AppModel {
    static let log = Logger(subsystem: "com.macloving.torrentia", category: "app")

    let environment: AppEnvironment
    let store = TorrentStore()
    let version = AppVersion()

    // Persistence
    @ObservationIgnored let bookmarks: BookmarkStore
    @ObservationIgnored let library: LibraryDatabase
    @ObservationIgnored let resumeStore: ResumeDataStore
    @ObservationIgnored let secrets: SecretStore
    @ObservationIgnored let log: BoundedLog
    @ObservationIgnored private let settingsDocument: JSONDocument<AppSettings>

    // Engine
    @ObservationIgnored private(set) var engine: TorrentEngine
    private(set) var phase: EnginePhase = .starting
    private(set) var session = SessionSnapshot()
    @ObservationIgnored let dockTile = DockTileController()
    private(set) var listenStatus = ListenStatus()
    private(set) var history = SpeedHistory(capacity: 3_600)

    // Settings (saved and applied after a short debounce)
    var settings: AppSettings {
        didSet { if settings != oldValue { settingsChanged(from: oldValue) } }
    }

    // Presentation
    var banners: [Banner] = []
    /// Whether the focus view (one torrent, full window) is shown instead of the library.
    var isInspectorPresented = false
    var inspectorTab: InspectorTab = .overview
    var presentedSheet: PresentedSheet? {
        didSet {
            // A torrent opened while another modal was up waits in the add queue: show it as soon
            // as that modal closes. (Not after closing an add sheet itself: that one handles its queue.)
            guard presentedSheet == nil else { return }
            if case .addTorrent = oldValue { return }
            if let next = add?.nextDraftID { presentedSheet = .addTorrent(next) }
        }
    }
    var removalRequest: RemovalRequest?
    var showOnboarding = false
    var downloadFolderPath: String?
    /// The folder for unfinished downloads, with access started; nil when that's off or
    /// the folder can't be reached (then downloads go straight to their destination).
    var incompleteFolderPath: String?
    private(set) var recoveries: [RecoveryEvent] = []
    var userMetadata: [TorrentID: TorrentUserMetadata] = [:]
    /// Torrents whose files should go to the Trash once libtorrent has released them.
    @ObservationIgnored var pendingTrash: [TorrentID: [URL]] = [:]
    @ObservationIgnored var policyOverrides = Set<TorrentID>()
    @ObservationIgnored var policyStopped = Set<TorrentID>()

    // Services
    @ObservationIgnored var add: AddTorrentController!
    @ObservationIgnored var automation: AutomationController!
    @ObservationIgnored var rss: RSSController!
    @ObservationIgnored var remote: RemoteAccessController!
    @ObservationIgnored var updates: UpdateController!
    @ObservationIgnored var notifications: NotificationController!
    @ObservationIgnored var player: PlayerController!
    @ObservationIgnored var statistics: StatisticsTracker!

    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var metadataSaveTask: Task<Void, Never>?
    @ObservationIgnored private var didStart = false
    @ObservationIgnored var isWindowVisible = true
    /// Set by the first SwiftUI view that appears, so AppKit code can open SwiftUI windows.
    @ObservationIgnored var openWindowAction: ((String) -> Void)?
    @ObservationIgnored var openSettingsAction: (() -> Void)?
    var focusSearchRequest = 0
    @ObservationIgnored var isQuitting = false
    @ObservationIgnored var reducedActivity = false

    init(environment: AppEnvironment = .shared) {
        self.environment = environment
        let state = environment.stateDirectory
        bookmarks = BookmarkStore(directory: state, securityScoped: environment.isSandboxed)
        library = LibraryDatabase(url: environment.libraryDatabaseURL)
        resumeStore = ResumeDataStore(directory: environment.resumeDirectory)
        log = BoundedLog(directory: environment.logsDirectory)
        settingsDocument = JSONDocument(store: AtomicFileStore(directory: state), name: "settings.json")

        let loaded = settingsDocument.load()
        var settings = loaded.value ?? AppSettings()
        if environment.skipOnboarding { settings.onboardingCompleted = true }
        if environment.allowLocalFixtures {
            settings.engine.localFixtureMode = true
            settings.engine.allowMultipleConnectionsPerIP = true
        }
        if settings.chosenListenPort == 0 || settings.engine.randomizePortOnLaunch {
            var generator = SystemRandomNumberGenerator()
            settings.chosenListenPort = EngineConfiguration.randomPort(using: &generator)
        }
        if settings.secretsNamespace == nil { settings.secretsNamespace = UUID().uuidString.lowercased() }
        secrets = environment.isUITesting ? InMemorySecretStore()
            : KeychainSecretStore(service: "com.macloving.torrentia.\(settings.secretsNamespace ?? "default")")
        self.settings = settings
        Self.mirrorMenuBarSetting(settings.showMenuBarItem)
        let appVersion = AppVersion()
        engine = TorrentEngine(resumeStore: resumeStore, configuration: settings.engine,
                               appVersion: SemanticVersion(appVersion.marketing) ?? SemanticVersion(major: 1, minor: 0, patch: 0))
        if let recovery = loaded.recovery { recoveries.append(recovery) }
        store.labels = settings.labels
        store.groups = settings.groups
        store.smartFilters = settings.smartFilters
        store.sort = settings.sort
        store.stallPolicy = settings.stallPolicy

        add = AddTorrentController(app: self)
        automation = AutomationController(app: self)
        rss = RSSController(app: self)
        remote = RemoteAccessController(app: self)
        updates = UpdateController(app: self)
        notifications = NotificationController(app: self)
        player = PlayerController(app: self)
        statistics = StatisticsTracker(app: self)
        store.userMetadataLookup = { [weak self] id in self?.userMetadata[id] }
    }

    // MARK: - Launch

    /// Starts everything. Safe to call more than once.
    func start() async {
        guard !didStart else { return }
        didStart = true
        phase = .starting
        try? saveSettingsNow()

        await bookmarks.load()
        if let recovery = await bookmarks.recovery { recoveries.append(recovery) }
        if let recovery = try? await library.open() { recoveries.append(recovery) }
        await resolveDownloadFolder()
        await resolveIncompleteFolder()
        // Regain access to every folder the user granted, so restored torrents can write.
        for record in await bookmarks.all where [.downloadFolder, .movedData, .watchedFolder].contains(record.role) {
            _ = try? await bookmarks.access(record.id)
        }

        do {
            let configuration = automation.effectiveEngineConfiguration(settings.engine)
            await engine.apply(configuration)
            let report = try await engine.start(listenPort: settings.chosenListenPort, proxyPassword: proxyPassword())
            recoveries.append(contentsOf: report.recoveries)
            for failure in report.failures {
                banners.append(Banner(id: "restore-\(failure.id.rawValue)", kind: .warning,
                                      title: String(localized: "A torrent couldn’t be restored"), message: failure.message))
            }
            phase = .running
        } catch {
            phase = .failed(error.localizedDescription)
            Self.log.error("Engine failed to start: \(error.localizedDescription, privacy: .public)")
            return
        }

        startEventLoop()
        let snapshots = await engine.allSnapshots()
        store.replaceAll(snapshots)
        userMetadata = (try? await library.allMetadata()) ?? [:]
        store.setUserMetadata(userMetadata)
        loadAllFileNames()
        await statistics.start()
        automation.start()
        startRefreshLoop()
        rss.start()
        // Keychain reads can take seconds; Remote Access starts off the launch path.
        Task { await remote.startIfEnabled() }
        updates.configure()
        presentRecoveries()
        if !settings.onboardingCompleted { showOnboarding = true }
        if !settings.resumePreviousSession, settings.onboardingCompleted {
            await engine.pause(Array(store.rows.keys))
        }
        if environment.fixtureLibraryCount > 0 { await QAFixtures.populateLibrary(self, count: environment.fixtureLibraryCount) }
        await log.append("app", "Started \(version) with \(snapshots.count) torrents")
        await QAAutomation.run(self)
    }

    private func presentRecoveries() {
        for recovery in recoveries {
            banners.append(Banner(id: "recovery-\(recovery.id)", kind: recovery.outcome == .restoredFromBackup ? .info : .warning,
                                  title: String(localized: "Recovered saved data"), message: recovery.message,
                                  actions: recovery.preservedCopy == nil ? [] : [Banner.Action(title: String(localized: "Show Preserved File"), id: "reveal-recovery")]))
            Task { await library.audit(AuditEntry(category: .recovery, event: recovery.outcome.rawValue, detail: recovery.fileName, succeeded: recovery.outcome == .restoredFromBackup)) }
        }
    }

    // MARK: - Download folder

    /// Starts access to the unfinished-downloads folder, if one is set and turned on.
    func resolveIncompleteFolder() async {
        guard settings.incompleteFolderEnabled, let key = settings.incompleteFolderBookmark,
              let url = try? await bookmarks.access(key) else { incompleteFolderPath = nil; return }
        incompleteFolderPath = url.path
    }

    /// The folder new torrents go to by default, with access started.
    func resolveDownloadFolder() async {
        if let key = settings.defaultDownloadBookmark, let url = try? await bookmarks.access(key) {
            downloadFolderPath = url.path
            banners.removeAll { $0.id == "no-folder" }
            return
        }
        try? FileManager.default.createDirectory(at: environment.fallbackDownloadsDirectory, withIntermediateDirectories: true)
        downloadFolderPath = environment.fallbackDownloadsDirectory.path
        if settings.onboardingCompleted && settings.defaultDownloadBookmark != nil {
            showBanner(Banner(id: "no-folder", kind: .warning, title: String(localized: "Download folder unavailable"),
                              message: String(localized: "Torrentia can’t reach your download folder. It may be on a disconnected drive, or access was removed. New downloads go to Torrentia’s own folder until you choose one again."),
                              actions: [Banner.Action(title: String(localized: "Choose Folder…"), id: "choose-folder")]))
        }
    }

    var isUsingFallbackFolder: Bool { downloadFolderPath == environment.fallbackDownloadsDirectory.path }

    /// Stores a folder picked in an open panel as the default destination.
    func setDefaultDownloadFolder(_ url: URL) async {
        do {
            let record = try await bookmarks.remember(url, role: .downloadFolder, key: "default-download-folder")
            settings.defaultDownloadBookmark = record.id
            await resolveDownloadFolder()
        } catch {
            showBanner(Banner(id: "folder-error", kind: .error, title: String(localized: "Couldn’t use that folder"), message: error.localizedDescription))
        }
    }

    // MARK: - Events

    private func startEventLoop() {
        eventTask?.cancel()
        let events = engine.events
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: EngineEvent) {
        switch event {
        case .statuses(let changed):
            store.apply(changed: changed)
            automation.evaluate(changed)
        case .added(let id):
            Task { [weak self] in
                guard let self, let snapshot = await self.engine.snapshot(id) else { return }
                self.store.apply(changed: [snapshot])
                self.loadFileNames(id)
            }
        case .removed(let id):
            store.remove(id)
            player.torrentRemoved(id)
            if let urls = pendingTrash.removeValue(forKey: id) { automation.moveToTrash(urls) }
            userMetadata.removeValue(forKey: id)
            Task { try? await library.removeMetadata([id]) }
        case .metadataReceived(let id):
            loadFileNames(id)
            automation.metadataArrived(id)
        case .finished(let id):
            automation.torrentFinished(id)
        case .fileCompleted(let id, let index):
            automation.fileCompleted(id, index: index)
        case .storageMoved(let id, _):
            Task { [weak self] in
                guard let self, let s = await self.engine.snapshot(id) else { return }
                self.store.apply(changed: [s])
            }
        case .storageMoveFailed(let id, let message):
            showBanner(Banner(id: "move-\(id.rawValue)", kind: .error, title: String(localized: "Couldn’t move “\(name(of: id))”"), message: message))
        case .fileError(let id, let message, let path, let code):
            automation.fileError(id, message: message, path: path, code: code)
        case .torrentError(let id, let message):
            automation.torrentError(id, message: message)
        case .resumeRejected(let id, let message):
            Task { await log.append("engine", "Resume data rejected for \(id.short): \(message)") }
        case .trackerProblem, .hashFailed, .fileRenamed:
            break
        case .fileRenameFailed(let id, _, let message):
            showBanner(Banner(id: "rename-\(id.rawValue)", kind: .error, title: String(localized: "Couldn’t rename the file"), message: message))
        case .session(let snapshot):
            if snapshot != session { session = snapshot }
            statistics.sessionUpdated(snapshot)
            dockTile.update(download: snapshot.payloadDownloadRate, upload: snapshot.payloadUploadRate,
                            enabled: settings.showSpeedsInDock)
            history.append(SpeedSample(date: Date(), download: snapshot.payloadDownloadRate, upload: snapshot.payloadUploadRate))
        case .listen(let status):
            listenStatus = status
        case .performanceWarning(let message):
            Task { await log.append("performance", message) }
        case .sessionError(let message):
            showBanner(Banner(id: "session-error", kind: .error, title: String(localized: "Network problem"), message: message))
        }
    }

    /// File names feed search only, so they load after launch, one torrent at a time at
    /// utility priority, instead of as one task per torrent competing with the first frames.
    private func loadAllFileNames() {
        let ids = Array(store.rows.keys)
        Task(priority: .utility) { [weak self] in
            for id in ids {
                guard let self, !Task.isCancelled else { return }
                guard let meta = await self.engine.metadata(id) else { continue }
                self.store.setFileNames(meta.visibleFiles.map(\.name), for: id)
            }
        }
    }

    func loadFileNames(_ id: TorrentID) {
        Task { [weak self] in
            guard let self, let meta = await self.engine.metadata(id) else { return }
            self.store.setFileNames(meta.visibleFiles.map(\.name), for: id)
        }
    }

    func name(of id: TorrentID) -> String { store.rows[id]?.name ?? id.short }

    // MARK: - Adaptive refresh

    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.engine.refresh()
                try? await Task.sleep(for: self.refreshInterval)
            }
        }
    }

    /// 1 s while visible and transferring, 2 s visible and idle, 5 s hidden; doubled under
    /// Low Power Mode or serious thermal pressure. Status polling is cheap because libtorrent
    /// only reports torrents that changed.
    var refreshInterval: Duration {
        let active = session.payloadDownloadRate > 0 || session.payloadUploadRate > 0 || store.hasActiveTorrents
        var seconds: Double = isWindowVisible ? (active ? 1 : 2) : 5
        if reducedActivity { seconds *= 2 }
        if player.isActive { seconds = min(seconds, 1) }
        return .milliseconds(Int(seconds * 1000))
    }

    func refreshNow() { Task { await engine.refresh() } }

    // MARK: - Settings

    /// The MenuBarExtra's `isInserted` binding must be an @AppStorage value (a computed
    /// binding into the model re-evaluates the scene endlessly), so the setting is mirrored.
    static let menuBarDefaultsKey = "showMenuBarExtra"
    private static func mirrorMenuBarSetting(_ value: Bool) {
        if UserDefaults.standard.bool(forKey: menuBarDefaultsKey) != value {
            UserDefaults.standard.set(value, forKey: menuBarDefaultsKey)
        }
    }

    private func settingsChanged(from old: AppSettings) {
        if settings.showMenuBarItem != old.showMenuBarItem { Self.mirrorMenuBarSetting(settings.showMenuBarItem) }
        if !settings.showSpeedsInDock { dockTile.reset() }
        store.labels = settings.labels
        store.groups = settings.groups
        store.smartFilters = settings.smartFilters
        store.stallPolicy = settings.stallPolicy
        if store.sort != settings.sort { store.sort = settings.sort }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            try? self.saveSettingsNow()
        }
        if old.engine != settings.engine || old.chosenListenPort != settings.chosenListenPort {
            applyEngineConfiguration()
        }
        automation.settingsChanged(from: old)
        if old.incompleteFolderEnabled != settings.incompleteFolderEnabled || old.incompleteFolderBookmark != settings.incompleteFolderBookmark {
            Task { await resolveIncompleteFolder() }
        }
        if old.remote != settings.remote { Task { await remote.configurationChanged() } }
        if old.automaticallyCheckForUpdates != settings.automaticallyCheckForUpdates || old.updateChannel != settings.updateChannel {
            updates.configure()
        }
        if old.rssEnabled != settings.rssEnabled { rss.start() }
    }

    func saveSettingsNow() throws {
        try settingsDocument.save(settings)
    }

    /// Applies the effective engine configuration: user settings, adjusted by the schedule,
    /// battery, thermal and VPN policies.
    func applyEngineConfiguration() {
        let configuration = automation.effectiveEngineConfiguration(settings.engine)
        let port = settings.chosenListenPort
        let password: String?? = .some(proxyPassword())
        Task { await engine.apply(configuration, listenPort: port, proxyPassword: password) }
    }

    /// The proxy password from the Keychain, only when the proxy uses authentication.
    func proxyPassword() -> String? {
        guard settings.engine.proxy.usesAuthentication, let data = try? secrets.get("proxy-password") else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Banners

    func showBanner(_ banner: Banner) {
        banners.removeAll { $0.id == banner.id }
        banners.append(banner)
        if banners.count > 4 { banners.removeFirst(banners.count - 4) }
    }

    func dismissBanner(_ id: String) { banners.removeAll { $0.id == id } }

    func performBannerAction(_ action: Banner.Action, banner: Banner) {
        switch action.id {
        case "choose-folder": presentedSheet = .chooseFolder
        case "reveal-recovery":
            if let url = recoveries.first(where: { "recovery-\($0.id)" == banner.id })?.preservedCopy {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case let id where id.hasPrefix("resume:"):
            let ids = id.dropFirst("resume:".count).split(separator: ",").compactMap { TorrentID(String($0)) }
            Task { await engine.resume(ids) }
        case let id where id.hasPrefix("select:"):
            if let torrent = TorrentID(String(id.dropFirst("select:".count))) {
                store.sidebar = .status(.all)
                store.selection = [torrent]
                isInspectorPresented = true
            }
        case "network-health": NotificationCenter.default.post(name: .openNetworkHealth, object: nil)
        default: break
        }
        dismissBanner(banner.id)
    }

    // MARK: - User metadata

    func updateMetadata(_ ids: [TorrentID], _ change: (inout TorrentUserMetadata) -> Void) {
        var changed: [TorrentID: TorrentUserMetadata] = [:]
        for id in ids {
            var meta = userMetadata[id] ?? TorrentUserMetadata()
            change(&meta)
            userMetadata[id] = meta
            changed[id] = meta
        }
        store.setUserMetadata(changed)
        // Debounced; the whole (small) table is written in one transaction so a cancelled
        // save never loses an earlier change.
        metadataSaveTask?.cancel()
        let snapshot = userMetadata
        metadataSaveTask = Task { [library] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            try? await library.setMetadata(snapshot)
        }
    }

    // MARK: - Termination

    /// Flushes resume data and state, then stops the engine. Bounded so quitting never hangs.
    func prepareForTermination() async {
        phase = .stopping
        refreshTask?.cancel()
        rss.stop()
        Self.log.notice("shutdown: stopping remote access")
        await remote.stop()
        automation.stop()
        player.stop()
        await statistics.flush()
        try? saveSettingsNow()
        Self.log.notice("shutdown: saving library")
        try? await library.setMetadata(userMetadata)
        try? await library.checkpointAndBackup()
        Self.log.notice("shutdown: stopping engine")
        await engine.stop(timeout: 4)
        Self.log.notice("shutdown: engine stopped")
        await bookmarks.stopAll()
        await log.close()
        eventTask?.cancel()
    }
}

extension Notification.Name {
    static let openNetworkHealth = Notification.Name("com.macloving.torrentia.openNetworkHealth")
    static let openAddMagnet = Notification.Name("com.macloving.torrentia.openAddMagnet")
    static let qaSettingsSection = Notification.Name("com.macloving.torrentia.qaSettingsSection")
}

/// Fixed-capacity ring of speed samples for charts.
struct SpeedSample: Equatable, Identifiable {
    var date: Date
    var download: Int64
    var upload: Int64
    var id: Date { date }
}

struct SpeedHistory: Equatable {
    private(set) var samples: [SpeedSample] = []
    let capacity: Int
    init(capacity: Int) { self.capacity = capacity }
    mutating func append(_ s: SpeedSample) {
        samples.append(s)
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
    }
    func recent(_ interval: TimeInterval, now: Date = Date()) -> [SpeedSample] {
        samples.filter { now.timeIntervalSince($0.date) <= interval }
    }
}
