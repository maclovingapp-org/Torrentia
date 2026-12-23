import Foundation
import TorrentiaDomain
import TorrentiaRemote

/// Everything the user configures, persisted atomically as JSON (with a last-known-good
/// backup). Secrets are never stored here — only flags saying a Keychain item exists.
///
/// Decoding tolerates missing keys so older settings files keep working as fields are added.
struct AppSettings: Codable, Equatable, Sendable {
    // General
    var onboardingCompleted = false
    var showMenuBarItem = false
    var showSpeedsInDock = true
    var rowDensity: RowDensity = .comfortable
    var confirmBeforeRemoving = true
    var resumePreviousSession = true
    var keepRunningInBackground = true
    var confirmQuitWithActiveTransfers = true
    var badgeFinishedDownloads = true

    // Downloads
    var defaultDownloadBookmark: String?
    var startTorrentsPaused = false
    var showAddSheetForFiles = true
    var showAddSheetForMagnets = true
    var preventSleepWhileDownloading = false
    var labelDestinations: [UUID: String] = [:]     // label → bookmark key
    var watchedFolderBookmark: String?
    var watchedFolderEnabled = false
    /// Unfinished downloads go here and move to their destination when they finish.
    var incompleteFolderEnabled = false
    var incompleteFolderBookmark: String?
    /// Unfinished files end in ".part" until they complete.
    var partSuffixEnabled = false
    /// Moves the original .torrent file to the Trash once it's added.
    var trashTorrentFileAfterAdding = false
    /// Shows the review sheet only for torrents with more than one file.
    var showAddSheetOnlyForMultipleFiles = false

    // Engine / bandwidth / queue / network
    var engine = EngineConfiguration()
    var chosenListenPort: Int = 0
    var schedule = BandwidthSchedule()
    var groups: [BandwidthGroup] = []
    var seedingLimits = SeedingLimits.none
    var stallPolicy = StallPolicy()
    var diskPressure = DiskPressurePolicy()
    var blocklist = BlocklistSettings()

    // Power
    var batteryPolicy: BatteryPolicy = .normal
    var respondToLowPowerMode = true
    var respondToThermalPressure = true

    // Organisation
    var labels: [TorrentLabel] = TorrentLabel.defaults
    var autoLabelRules: [AutoLabelRule] = []
    var smartFilters: [SmartFilter] = []
    var sort = TorrentSortDescriptor.default

    // Security & privacy
    var inspectBeforeAdding = true
    var quarantineDownloads = true

    // Remote
    var remote = RemoteAccessConfiguration()
    var remoteCertificateFingerprint: String?
    /// Whether a Remote Access password verifier exists in the Keychain. Lets Settings show
    /// the state without reading the Keychain (which can prompt after the app is re-signed).
    var remotePasswordConfigured = false
    /// Random per-library suffix for the Keychain service name, so separate libraries (and
    /// items left behind by other builds) never share or touch each other's secrets.
    var secretsNamespace: String?

    // Automation
    var rssEnabled = true
    var completionActions = CompletionActionSettings()

    // Notifications (authorization is only requested when one of these is turned on)
    var notifyOnCompletion = false
    var notifyOnError = false
    var notifyOnRSSDownload = false
    var notifyOnSeedingFinished = false
    var notifyOnWatchedFolderAdd = false
    var notifyOnScheduleChange = false
    /// System sound names played when a download or seeding finishes (nil plays nothing).
    var downloadFinishedSound: String?
    var seedingFinishedSound: String?

    // Updates
    var automaticallyCheckForUpdates = true
    var updateChannel: UpdateChannel = .stable

    init() {}

    enum RowDensity: String, Codable, CaseIterable, Identifiable, Sendable {
        case compact, comfortable
        var id: String { rawValue }
        var title: String { self == .compact ? String(localized: "Compact") : String(localized: "Comfortable") }
    }

    enum BatteryPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
        case normal, reduceActivity, pauseOnBattery
        var id: String { rawValue }
        var title: String {
            switch self {
            case .normal: String(localized: "Transfer normally")
            case .reduceActivity: String(localized: "Use alternative speeds on battery")
            case .pauseOnBattery: String(localized: "Pause transfers on battery")
            }
        }
    }

    enum UpdateChannel: String, Codable, CaseIterable, Identifiable, Sendable {
        case stable, beta
        var id: String { rawValue }
        var title: String { self == .stable ? String(localized: "Stable") : String(localized: "Beta") }
    }

    struct BlocklistSettings: Codable, Equatable, Sendable {
        var isEnabled = false
        var urlString = ""
        var fileBookmark: String?
        var lastUpdated: Date?
        var ruleCount = 0
        var lastError: String?
        var autoUpdateDays = 7
    }

    struct CompletionActionSettings: Codable, Equatable, Sendable {
        var revealInFinder = false
        var moveToBookmark: String?
        var applyLabel: UUID?
        var stopSeeding = false
        var openWithAppBookmark: String?
        /// User scripts are an advanced, explicit opt-in (off by default).
        var scriptsEnabled = false
        var scriptName: String?
        var scriptEvents: Set<ScriptEvent> = [.completed]

        enum ScriptEvent: String, Codable, CaseIterable, Identifiable, Sendable {
            case added, completed, seedingFinished, error
            var id: String { rawValue }
            var title: String {
                switch self {
                case .added: String(localized: "Run when a torrent is added")
                case .completed: String(localized: "Run when a download finishes")
                case .seedingFinished: String(localized: "Run when seeding finishes")
                case .error: String(localized: "Run when a torrent stops with an error")
                }
            }
        }
    }

    // MARK: Lenient decoding

    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func d<T: Decodable>(_ key: CodingKeys, _ current: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? current }
        onboardingCompleted = d(.onboardingCompleted, onboardingCompleted)
        showMenuBarItem = d(.showMenuBarItem, showMenuBarItem)
        showSpeedsInDock = d(.showSpeedsInDock, showSpeedsInDock)
        rowDensity = d(.rowDensity, rowDensity)
        confirmBeforeRemoving = d(.confirmBeforeRemoving, confirmBeforeRemoving)
        resumePreviousSession = d(.resumePreviousSession, resumePreviousSession)
        keepRunningInBackground = d(.keepRunningInBackground, keepRunningInBackground)
        confirmQuitWithActiveTransfers = d(.confirmQuitWithActiveTransfers, confirmQuitWithActiveTransfers)
        badgeFinishedDownloads = d(.badgeFinishedDownloads, badgeFinishedDownloads)
        defaultDownloadBookmark = d(.defaultDownloadBookmark, defaultDownloadBookmark)
        startTorrentsPaused = d(.startTorrentsPaused, startTorrentsPaused)
        showAddSheetForFiles = d(.showAddSheetForFiles, showAddSheetForFiles)
        showAddSheetForMagnets = d(.showAddSheetForMagnets, showAddSheetForMagnets)
        preventSleepWhileDownloading = d(.preventSleepWhileDownloading, preventSleepWhileDownloading)
        labelDestinations = d(.labelDestinations, labelDestinations)
        watchedFolderBookmark = d(.watchedFolderBookmark, watchedFolderBookmark)
        watchedFolderEnabled = d(.watchedFolderEnabled, watchedFolderEnabled)
        incompleteFolderEnabled = d(.incompleteFolderEnabled, incompleteFolderEnabled)
        incompleteFolderBookmark = d(.incompleteFolderBookmark, incompleteFolderBookmark)
        partSuffixEnabled = d(.partSuffixEnabled, partSuffixEnabled)
        trashTorrentFileAfterAdding = d(.trashTorrentFileAfterAdding, trashTorrentFileAfterAdding)
        showAddSheetOnlyForMultipleFiles = d(.showAddSheetOnlyForMultipleFiles, showAddSheetOnlyForMultipleFiles)
        engine = d(.engine, engine)
        chosenListenPort = d(.chosenListenPort, chosenListenPort)
        schedule = d(.schedule, schedule)
        groups = d(.groups, groups)
        seedingLimits = d(.seedingLimits, seedingLimits)
        stallPolicy = d(.stallPolicy, stallPolicy)
        diskPressure = d(.diskPressure, diskPressure)
        blocklist = d(.blocklist, blocklist)
        batteryPolicy = d(.batteryPolicy, batteryPolicy)
        respondToLowPowerMode = d(.respondToLowPowerMode, respondToLowPowerMode)
        respondToThermalPressure = d(.respondToThermalPressure, respondToThermalPressure)
        labels = d(.labels, labels)
        autoLabelRules = d(.autoLabelRules, autoLabelRules)
        smartFilters = d(.smartFilters, smartFilters)
        sort = d(.sort, sort)
        inspectBeforeAdding = d(.inspectBeforeAdding, inspectBeforeAdding)
        quarantineDownloads = d(.quarantineDownloads, quarantineDownloads)
        remote = d(.remote, remote)
        remoteCertificateFingerprint = d(.remoteCertificateFingerprint, remoteCertificateFingerprint)
        remotePasswordConfigured = d(.remotePasswordConfigured, remotePasswordConfigured)
        secretsNamespace = d(.secretsNamespace, secretsNamespace)
        rssEnabled = d(.rssEnabled, rssEnabled)
        completionActions = d(.completionActions, completionActions)
        notifyOnCompletion = d(.notifyOnCompletion, notifyOnCompletion)
        notifyOnError = d(.notifyOnError, notifyOnError)
        notifyOnRSSDownload = d(.notifyOnRSSDownload, notifyOnRSSDownload)
        notifyOnSeedingFinished = d(.notifyOnSeedingFinished, notifyOnSeedingFinished)
        notifyOnWatchedFolderAdd = d(.notifyOnWatchedFolderAdd, notifyOnWatchedFolderAdd)
        notifyOnScheduleChange = d(.notifyOnScheduleChange, notifyOnScheduleChange)
        downloadFinishedSound = d(.downloadFinishedSound, downloadFinishedSound)
        seedingFinishedSound = d(.seedingFinishedSound, seedingFinishedSound)
        automaticallyCheckForUpdates = d(.automaticallyCheckForUpdates, automaticallyCheckForUpdates)
        updateChannel = d(.updateChannel, updateChannel)
    }

    private enum CodingKeys: String, CodingKey {
        case onboardingCompleted, showMenuBarItem, showSpeedsInDock, rowDensity, confirmBeforeRemoving, resumePreviousSession, keepRunningInBackground
        case confirmQuitWithActiveTransfers, badgeFinishedDownloads
        case defaultDownloadBookmark, startTorrentsPaused, showAddSheetForFiles, showAddSheetForMagnets, preventSleepWhileDownloading
        case labelDestinations, watchedFolderBookmark, watchedFolderEnabled
        case incompleteFolderEnabled, incompleteFolderBookmark, partSuffixEnabled, trashTorrentFileAfterAdding, showAddSheetOnlyForMultipleFiles
        case engine, chosenListenPort, schedule, groups, seedingLimits, stallPolicy, diskPressure, blocklist
        case batteryPolicy, respondToLowPowerMode, respondToThermalPressure
        case labels, autoLabelRules, smartFilters, sort, inspectBeforeAdding, quarantineDownloads, remote, remoteCertificateFingerprint, remotePasswordConfigured, secretsNamespace
        case rssEnabled, completionActions, notifyOnCompletion, notifyOnError, notifyOnRSSDownload
        case notifyOnSeedingFinished, notifyOnWatchedFolderAdd, notifyOnScheduleChange, downloadFinishedSound, seedingFinishedSound
        case automaticallyCheckForUpdates, updateChannel
    }
}

extension TorrentLabel {
    static let defaults: [TorrentLabel] = [
        TorrentLabel(name: String(localized: "Linux ISOs"), color: .blue, symbolName: "externaldrive"),
        TorrentLabel(name: String(localized: "Media"), color: .purple, symbolName: "film"),
        TorrentLabel(name: String(localized: "Work"), color: .orange, symbolName: "briefcase"),
    ]
}

/// Per-section defaults, so Settings can offer "Restore Defaults" for one section at a time.
enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general, downloads, bandwidth, queue, network, privacy, remote, automation, notifications, updates, advanced, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .downloads: String(localized: "Downloads")
        case .bandwidth: String(localized: "Bandwidth")
        case .queue: String(localized: "Queue")
        case .network: String(localized: "Network")
        case .privacy: String(localized: "Privacy & Security")
        case .remote: String(localized: "Remote Access")
        case .automation: String(localized: "RSS & Automation")
        case .notifications: String(localized: "Notifications")
        case .updates: String(localized: "Updates")
        case .advanced: String(localized: "Advanced")
        case .about: String(localized: "About")
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .downloads: "arrow.down.circle"
        case .bandwidth: "speedometer"
        case .queue: "list.number"
        case .network: "network"
        case .privacy: "lock.shield"
        case .remote: "iphone.and.arrow.forward"
        case .automation: "dot.radiowaves.up.forward"
        case .notifications: "bell.badge"
        case .updates: "arrow.triangle.2.circlepath"
        case .advanced: "wrench.and.screwdriver"
        case .about: "info.circle"
        }
    }

    /// Search keywords beyond the title, so the Settings search finds sections by content.
    var keywords: [String] {
        switch self {
        case .general: ["menu bar", "density", "rows", "confirm", "resume", "background", "dock"]
        case .downloads: ["folder", "destination", "paused", "sleep", "watched", "add sheet", "label", "incomplete", "unfinished", "part", "trash"]
        case .bandwidth: ["speed", "limit", "alternative", "schedule", "turtle", "groups", "rate"]
        case .queue: ["active", "seeding", "ratio", "idle", "stalled", "limits", "disk space"]
        case .network: ["port", "upnp", "nat-pmp", "dht", "pex", "lsd", "utp", "tcp", "ipv6", "proxy", "socks", "vpn", "interface", "encryption", "firewall"]
        case .privacy: ["blocklist", "ip filter", "quarantine", "security", "anonymous", "trackers"]
        case .remote: ["web", "pairing", "password", "tls", "lan", "sessions", "audit"]
        case .automation: ["rss", "feeds", "rules", "completion", "script", "actions"]
        case .notifications: ["alerts", "complete", "error", "sound", "seeding", "schedule"]
        case .updates: ["sparkle", "beta", "channel", "version"]
        case .advanced: ["cache", "disk", "memory", "threads", "diagnostics", "logs", "power", "battery", "thermal"]
        case .about: ["version", "license", "notices", "libtorrent", "credits"]
        }
    }

    func restoreDefaults(in s: inout AppSettings) {
        let d = AppSettings()
        let e = EngineConfiguration()
        switch self {
        case .general:
            s.showMenuBarItem = d.showMenuBarItem; s.showSpeedsInDock = d.showSpeedsInDock; s.rowDensity = d.rowDensity
            s.confirmBeforeRemoving = d.confirmBeforeRemoving; s.resumePreviousSession = d.resumePreviousSession
            s.keepRunningInBackground = d.keepRunningInBackground
            s.confirmQuitWithActiveTransfers = d.confirmQuitWithActiveTransfers; s.badgeFinishedDownloads = d.badgeFinishedDownloads
        case .downloads:
            s.startTorrentsPaused = d.startTorrentsPaused; s.showAddSheetForFiles = d.showAddSheetForFiles
            s.showAddSheetForMagnets = d.showAddSheetForMagnets; s.preventSleepWhileDownloading = d.preventSleepWhileDownloading
            s.engine.preallocateFiles = e.preallocateFiles
            s.incompleteFolderEnabled = d.incompleteFolderEnabled; s.partSuffixEnabled = d.partSuffixEnabled
            s.trashTorrentFileAfterAdding = d.trashTorrentFileAfterAdding
            s.showAddSheetOnlyForMultipleFiles = d.showAddSheetOnlyForMultipleFiles
        case .bandwidth:
            s.engine.downloadLimit = e.downloadLimit; s.engine.uploadLimit = e.uploadLimit
            s.engine.alternativeDownloadLimit = e.alternativeDownloadLimit; s.engine.alternativeUploadLimit = e.alternativeUploadLimit
            s.engine.alternativeSpeedsEnabled = false; s.engine.limitLocalPeers = e.limitLocalPeers
            s.schedule = d.schedule
        case .queue:
            s.engine.maxActiveDownloads = e.maxActiveDownloads; s.engine.maxActiveSeeds = e.maxActiveSeeds
            s.engine.maxActiveTorrents = e.maxActiveTorrents; s.engine.dontCountSlowTorrents = e.dontCountSlowTorrents
            s.seedingLimits = d.seedingLimits; s.stallPolicy = d.stallPolicy; s.diskPressure = d.diskPressure
        case .network:
            let port = s.chosenListenPort
            s.engine.randomizePortOnLaunch = e.randomizePortOnLaunch
            s.engine.enableTCP = e.enableTCP; s.engine.enableUTP = e.enableUTP
            s.engine.enableIPv4 = e.enableIPv4; s.engine.enableIPv6 = e.enableIPv6
            s.engine.enableDHT = e.enableDHT; s.engine.enablePEX = e.enablePEX; s.engine.enableLSD = e.enableLSD
            s.engine.enableUPnP = e.enableUPnP; s.engine.enableNATPMP = e.enableNATPMP
            s.engine.encryption = e.encryption; s.engine.proxy = e.proxy
            s.engine.bindInterface = nil; s.engine.vpnOnlyMode = false
            s.engine.maxConnections = e.maxConnections; s.engine.maxConnectionsPerTorrent = e.maxConnectionsPerTorrent
            s.engine.uploadSlots = e.uploadSlots; s.engine.uploadSlotsPerTorrent = e.uploadSlotsPerTorrent
            s.chosenListenPort = port
        case .privacy:
            s.inspectBeforeAdding = d.inspectBeforeAdding; s.quarantineDownloads = d.quarantineDownloads
            s.engine.anonymousMode = e.anonymousMode; s.engine.defaultTrackers = e.defaultTrackers
            s.blocklist = d.blocklist
        case .remote:
            s.remote = d.remote
        case .automation:
            s.rssEnabled = d.rssEnabled; s.completionActions = d.completionActions
        case .notifications:
            s.notifyOnCompletion = d.notifyOnCompletion; s.notifyOnError = d.notifyOnError; s.notifyOnRSSDownload = d.notifyOnRSSDownload
            s.notifyOnSeedingFinished = d.notifyOnSeedingFinished; s.notifyOnWatchedFolderAdd = d.notifyOnWatchedFolderAdd
            s.notifyOnScheduleChange = d.notifyOnScheduleChange
            s.downloadFinishedSound = d.downloadFinishedSound; s.seedingFinishedSound = d.seedingFinishedSound
        case .updates:
            s.automaticallyCheckForUpdates = d.automaticallyCheckForUpdates; s.updateChannel = d.updateChannel
        case .advanced:
            s.engine.diskBackend = e.diskBackend; s.engine.maxQueuedDiskMiB = e.maxQueuedDiskMiB
            s.engine.diskThreads = e.diskThreads; s.engine.hashingThreads = e.hashingThreads
            s.engine.dhtBootstrapNodes = e.dhtBootstrapNodes
            s.batteryPolicy = d.batteryPolicy; s.respondToLowPowerMode = d.respondToLowPowerMode
            s.respondToThermalPressure = d.respondToThermalPressure
        case .about:
            break
        }
    }
}
