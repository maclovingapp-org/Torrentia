import AppKit
import Foundation
import os
import TorrentiaDomain
import TorrentiaEngine
import TorrentiaPersistence

/// Rules that act on torrents without the user: schedules, seeding limits, disk space,
/// drives, VPN binding, power, bandwidth groups, completion actions and quarantine.
@MainActor
final class AutomationController {
    unowned let app: AppModel
    let sleepAssertion = SleepAssertion()
    let power = PowerMonitor()
    let system = SystemEventsMonitor()

    private(set) var scheduleMode: ScheduleMode?
    private(set) var vpnInterfaceMissing = false
    private(set) var diskPausedIDs = Set<TorrentID>()
    private(set) var volumePausedIDs: [String: Set<TorrentID>] = [:]
    private var sessionPausedByPolicy = false
    /// Periodic checks, keyed by name. Each runs only while its feature is configured, so an
    /// idle library with default settings has no automation wakeups at all.
    private var pollers: [String: Task<Void, Never>] = [:]
    private var errorBannerTimes: [TorrentID: Date] = [:]
    /// Torrents whose engine limits the balancer set, so they get their own limits back when
    /// they're no longer balanced.
    private var balanced: Set<TorrentID> = []
    /// Whether the balancer, not the engine, enforces the global limit in each direction.
    private(set) var managesGlobal: (down: Bool, up: Bool) = (false, false)
    /// Set after the first schedule evaluation, so launching inside a rule doesn't notify.
    private var scheduleEvaluated = false

    init(app: AppModel) { self.app = app }

    func start() {
        power.onChange = { [weak self] in self?.policyInputsChanged() }
        power.start()
        system.onVolumeUnmounted = { [weak self] url in self?.volumeUnmounted(url) }
        system.onVolumeMounted = { [weak self] url in self?.volumeMounted(url) }
        system.onInterfacesChanged = { [weak self] in self?.checkVPNInterface() }
        system.onWake = { [weak self] in self?.app.refreshNow() }
        system.start()
        checkVPNInterface()
        evaluateSchedule()

        updatePollers()
        if app.settings.blocklist.isEnabled { Task { await reloadBlocklist(download: false) } }
    }

    /// Adds .torrent files dropped into the watched folder, then moves them into "Added"
    /// so they're never added twice.
    func scanWatchedFolder() async {
        guard app.settings.watchedFolderEnabled, let key = app.settings.watchedFolderBookmark,
              let folder = try? await app.bookmarks.access(key) else { return }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return }
        // A file that is still being copied in is left for the next check.
        let torrents = items.filter { url in
            guard url.pathExtension.lowercased() == "torrent",
                  let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]), (values.fileSize ?? 0) > 0 else { return false }
            return abs(values.contentModificationDate?.timeIntervalSinceNow ?? -60) > 3
        }
        guard !torrents.isEmpty else { return }
        let added = folder.appendingPathComponent("Added", isDirectory: true)
        try? fm.createDirectory(at: added, withIntermediateDirectories: true)
        app.add.open(fileURLs: torrents, origin: .watchedFolder)
        if app.settings.notifyOnWatchedFolderAdd {
            let names = torrents.map { $0.deletingPathExtension().lastPathComponent }
            app.notifications.post(title: names.count == 1 ? String(localized: "Added from your watched folder")
                                                           : String(localized: "Added \(names.count) torrents from your watched folder"),
                                   body: ListFormatter.localizedString(byJoining: Array(names.prefix(3))), torrent: nil)
        }
        for url in torrents {
            if app.settings.trashTorrentFileAfterAdding, (try? fm.trashItem(at: url, resultingItemURL: nil)) != nil { continue }
            var target = added.appendingPathComponent(url.lastPathComponent)
            if fm.fileExists(atPath: target.path) {
                target = added.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-\(Int(Date().timeIntervalSince1970)).torrent")
            }
            try? fm.moveItem(at: url, to: target)
        }
    }

    /// Starts or cancels the periodic checks to match the current settings.
    func updatePollers() {
        let s = app.settings
        setPoller("schedule", enabled: s.schedule.isEnabled) { [weak self] in
            try? await Task.sleep(until: .now + .seconds(max(1, BandwidthSchedule.nextEvaluation(after: Date()).timeIntervalSinceNow)),
                                  tolerance: .seconds(1))
            self?.evaluateSchedule()
        }
        setPoller("disk", enabled: s.diskPressure.isEnabled) { [weak self] in
            try? await Task.sleep(for: .seconds(30), tolerance: .seconds(5))
            await self?.checkDiskSpace()
        }
        setPoller("groups", enabled: s.groups.contains { $0.downloadLimit > 0 || $0.uploadLimit > 0 } || needsPriorityBalancing) { [weak self] in
            try? await Task.sleep(for: .seconds(3), tolerance: .seconds(1))
            self?.rebalanceGroups()
        }
        setPoller("watched", enabled: s.watchedFolderEnabled && s.watchedFolderBookmark != nil) { [weak self] in
            try? await Task.sleep(for: .seconds(15), tolerance: .seconds(3))
            await self?.scanWatchedFolder()
        }
        setPoller("blocklist", enabled: s.blocklist.isEnabled && s.blocklist.autoUpdateDays > 0 && !s.blocklist.urlString.isEmpty) { [weak self] in
            let current = self?.app.settings.blocklist
            let wait = BlocklistSchedule.secondsUntilDue(lastUpdated: current?.lastUpdated, everyDays: current?.autoUpdateDays ?? 0, now: Date())
            try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(60))
            guard let self, !Task.isCancelled else { return }
            let b = self.app.settings.blocklist
            if BlocklistSchedule.isDue(lastUpdated: b.lastUpdated, everyDays: b.autoUpdateDays, now: Date()) {
                await self.reloadBlocklist(download: true)
                // A failed download is retried after an hour, not in a tight loop.
                if self.app.settings.blocklist.lastError != nil { try? await Task.sleep(for: .seconds(3600)) }
            }
        }
    }

    private func setPoller(_ key: String, enabled: Bool, tick: @escaping @MainActor () async -> Void) {
        guard enabled else { pollers.removeValue(forKey: key)?.cancel(); return }
        guard pollers[key] == nil else { return }
        pollers[key] = Task { while !Task.isCancelled { await tick() } }
    }

    func stop() {
        pollers.values.forEach { $0.cancel() }
        pollers.removeAll()
        power.stop()
        system.stop()
        sleepAssertion.set(false, reason: "")
    }

    // MARK: Effective configuration

    /// The configuration the engine runs with: the scheduled one, with any global limit the
    /// balancer enforces itself lifted from the engine.
    func effectiveEngineConfiguration(_ base: EngineConfiguration) -> EngineConfiguration {
        var c = scheduledEngineConfiguration(base)
        if managesGlobal.down { c.downloadLimit = 0; c.alternativeDownloadLimit = 0 }
        if managesGlobal.up { c.uploadLimit = 0; c.alternativeUploadLimit = 0 }
        return c
    }

    /// User settings adjusted by schedule, battery, Low Power Mode and thermal state.
    func scheduledEngineConfiguration(_ base: EngineConfiguration) -> EngineConfiguration {
        var c = base
        switch scheduleMode {
        case .alternativeSpeeds?: c.alternativeSpeedsEnabled = true
        case .limited(let down, let up)?:
            if !c.alternativeSpeedsEnabled { c.downloadLimit = down; c.uploadLimit = up }
        default: break
        }
        if power.isOnBattery && app.settings.batteryPolicy == .reduceActivity { c.alternativeSpeedsEnabled = true }
        if power.isLowPowerMode && app.settings.respondToLowPowerMode {
            c.hashingThreads = 1
            c.diskThreads = min(c.diskThreads, 2)
        }
        if power.isUnderThermalPressure && app.settings.respondToThermalPressure {
            c.hashingThreads = 1
        }
        return c
    }

    /// Whether any policy wants the whole session paused (schedule, battery, VPN).
    var sessionPauseReason: String? {
        if vpnInterfaceMissing { return String(localized: "VPN-only mode: the selected network interface is unavailable.") }
        if case .paused? = scheduleMode { return String(localized: "Paused by your bandwidth schedule.") }
        if power.isOnBattery && app.settings.batteryPolicy == .pauseOnBattery { return String(localized: "Paused while on battery power.") }
        return nil
    }

    var isAlternativeSpeedActive: Bool { scheduledEngineConfiguration(app.settings.engine).alternativeSpeedsEnabled }

    private func policyInputsChanged() {
        app.reducedActivity = (power.isLowPowerMode && app.settings.respondToLowPowerMode)
            || (power.isUnderThermalPressure && app.settings.respondToThermalPressure)
        app.applyEngineConfiguration()
        applySessionPause()
    }

    private func applySessionPause() {
        let reason = sessionPauseReason
        let shouldPause = reason != nil
        guard shouldPause != sessionPausedByPolicy else { return }
        sessionPausedByPolicy = shouldPause
        Task { await app.engine.setSessionPaused(shouldPause) }
        if let reason {
            app.showBanner(Banner(id: "session-paused", kind: .info, title: String(localized: "Transfers paused"), message: reason))
        } else {
            app.dismissBanner("session-paused")
        }
    }

    func settingsChanged(from old: AppSettings) {
        let s = app.settings
        if old.schedule != s.schedule { evaluateSchedule() }
        if old.batteryPolicy != s.batteryPolicy || old.respondToLowPowerMode != s.respondToLowPowerMode
            || old.respondToThermalPressure != s.respondToThermalPressure {
            policyInputsChanged()
        }
        if old.engine.vpnOnlyMode != s.engine.vpnOnlyMode || old.engine.bindInterface != s.engine.bindInterface { checkVPNInterface() }
        if !s.preventSleepWhileDownloading { sleepAssertion.set(false, reason: "") }
        if old.groups != s.groups { rebalanceGroups() }
        if old.partSuffixEnabled != s.partSuffixEnabled { partSuffixSettingChanged(enabled: s.partSuffixEnabled) }
        if old.blocklist.autoUpdateDays != s.blocklist.autoUpdateDays || old.blocklist.urlString != s.blocklist.urlString {
            pollers.removeValue(forKey: "blocklist")?.cancel()
        }
        if old.blocklist.isEnabled != s.blocklist.isEnabled {
            Task { await reloadBlocklist(download: s.blocklist.isEnabled && s.blocklist.lastUpdated == nil) }
        }
        updatePollers()
    }

    // MARK: Schedule

    func evaluateSchedule(now: Date = Date()) {
        let mode = app.settings.schedule.activeMode(at: now)
        defer { scheduleEvaluated = true }
        guard mode != scheduleMode else { return }
        let previous = scheduleMode
        scheduleMode = mode
        if scheduleEvaluated, app.settings.notifyOnScheduleChange,
           let text = ScheduleChangeText.describe(from: previous, to: mode) {
            app.notifications.post(title: text.title, body: text.body, torrent: nil)
        }
        app.applyEngineConfiguration()
        applySessionPause()
    }

    // MARK: Status-driven policies

    func evaluate(_ changed: [TorrentSnapshot]) {
        let now = Date()
        for snapshot in changed where !app.policyOverrides.contains(snapshot.id) && !app.policyStopped.contains(snapshot.id) {
            let override = app.userMetadata[snapshot.id]?.seedingLimits
            guard let decision = SeedingPolicy.evaluate(snapshot, global: app.settings.seedingLimits, override: override, now: now) else { continue }
            // While the schedule, battery or VPN rule has the whole session paused, nothing can
            // upload, so "idle" says nothing about the torrent.
            if case .idle = decision.reason, sessionPausedByPolicy { continue }
            app.policyStopped.insert(snapshot.id)
            let reason = switch decision.reason {
            case .ratio: String(localized: "reached its ratio limit")
            case .seedingTime: String(localized: "reached its seeding time limit")
            case .idle: String(localized: "was idle for too long")
            }
            Task { await app.log.append("policy", "\(snapshot.name) \(reason)") }
            seedingFinished(snapshot.id, name: snapshot.name)
            switch decision.action {
            case .pause: app.pause([snapshot.id])
            case .remove: app.performRemoval(RemovalRequest(torrentIDs: [snapshot.id], deleteData: false, names: [snapshot.name],
                                                           destinations: [snapshot.savePath], totalBytes: snapshot.doneBytes))
            }
        }
        if app.settings.preventSleepWhileDownloading {
            let downloading = app.store.rows.values.contains { $0.snapshot.activity == .downloading && $0.snapshot.downloadRate > 0 }
            sleepAssertion.set(downloading, reason: String(localized: "Torrentia is downloading"))
        }
    }

    // MARK: Disk space and drives

    func checkDiskSpace() async {
        let policy = app.settings.diskPressure
        guard policy.isEnabled else { return }
        let downloading = app.store.rows.values.filter { $0.snapshot.activity.isDownloadingLike && !$0.snapshot.isPaused }
        var byPath: [String: [TorrentID]] = [:]
        for row in downloading { byPath[row.snapshot.savePath, default: []].append(row.id) }
        for (path, ids) in byPath {
            let free = await Task.detached {
                (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            }.value
            guard let free, policy.shouldPauseDownloads(freeBytes: free) else { continue }
            diskPausedIDs.formUnion(ids)
            app.pause(ids)
            app.showBanner(Banner(id: "disk-space", kind: .warning, title: String(localized: "Downloads paused to save disk space"),
                                  message: String(localized: "Less than \(TransferFormat.bytes(policy.minimumFreeBytes)) is free on the volume containing “\(URL(fileURLWithPath: path).lastPathComponent)”. Free up space, then resume."),
                                  actions: [Banner.Action(title: String(localized: "Resume"), id: "resume:" + ids.map(\.rawValue).joined(separator: ","))]))
        }
    }

    private func volumeUnmounted(_ volume: URL) {
        let prefix = volume.standardizedFileURL.path
        let affected = app.store.rows.values.filter { $0.snapshot.savePath.hasPrefix(prefix + "/") || $0.snapshot.savePath == prefix }
        guard !affected.isEmpty else { return }
        let ids = affected.filter { !$0.snapshot.isPaused }.map(\.id)
        volumePausedIDs[prefix, default: []].formUnion(ids)
        app.pause(ids)
        app.showBanner(Banner(id: "volume-\(prefix)", kind: .warning, title: String(localized: "“\(volume.lastPathComponent)” was disconnected"),
                              message: String(localized: "\(affected.count) torrent(s) store data there and were paused. Nothing was deleted; they’ll resume when the drive is back.")))
    }

    private func volumeMounted(_ volume: URL) {
        let prefix = volume.standardizedFileURL.path
        guard let ids = volumePausedIDs.removeValue(forKey: prefix), !ids.isEmpty else { return }
        Task {
            for id in ids { if let path = app.store.rows[id]?.snapshot.savePath { await app.bookmarks.accessCovering(path: path) } }
            await app.engine.clearErrors(Array(ids))
            app.start(Array(ids))
            app.dismissBanner("volume-\(prefix)")
        }
    }

    // MARK: VPN-only binding

    private func checkVPNInterface() {
        let s = app.settings.engine
        let missing = s.vpnOnlyMode && !(s.bindInterface ?? "").isEmpty && !NetworkDiagnostics.interfaceIsAvailable(s.bindInterface ?? "")
        guard missing != vpnInterfaceMissing else { return }
        vpnInterfaceMissing = missing
        applySessionPause()
    }

    // MARK: Bandwidth groups, priorities and per-torrent limits

    /// Whether any torrent has a priority or ignores the global limits, so the balancer must run.
    var needsPriorityBalancing: Bool {
        app.userMetadata.values.contains { ($0.bandwidthPriority ?? .normal) != .normal || ($0.ignoresGlobalLimits ?? false) }
    }

    /// Recomputes every torrent's engine limits from its own limits, its bandwidth group and
    /// its priority. Runs every few seconds while groups or priorities need it.
    func rebalanceGroups() {
        let scheduled = scheduledEngineConfiguration(app.settings.engine)
        let members = app.store.rows.values.map { row -> LimitBalancer.Member in
            let s = row.snapshot
            let meta = app.userMetadata[row.id]
            return LimitBalancer.Member(
                id: row.id, groupID: row.groupID, priority: meta?.bandwidthPriority ?? .normal,
                ignoresGlobal: meta?.ignoresGlobalLimits ?? false,
                userDown: userLimits(row).down, userUp: userLimits(row).up,
                isActive: !s.isPaused && (s.activity.isDownloadingLike || s.activity == .seeding),
                downRate: Int(s.downloadRate), upRate: Int(s.uploadRate))
        }
        let result = LimitBalancer.compute(members: members, groups: app.settings.groups,
                                           globalDown: scheduled.effectiveDownloadLimit, globalUp: scheduled.effectiveUploadLimit)
        if (result.managesGlobalDown, result.managesGlobalUp) != managesGlobal {
            managesGlobal = (result.managesGlobalDown, result.managesGlobalUp)
            app.applyEngineConfiguration()
        }
        let limitedGroups = Set(app.settings.groups.filter { $0.downloadLimit > 0 || $0.uploadLimit > 0 }.map(\.id))
        let managedNow = Set(members.filter { m in
            result.managesGlobalDown || result.managesGlobalUp || m.groupID.map(limitedGroups.contains) == true
        }.map(\.id))
        // No longer balanced: back to the user's own limits.
        for id in balanced.subtracting(managedNow) {
            guard let row = app.store.rows[id] else { continue }
            let own = userLimits(row)
            if row.snapshot.downloadLimit != own.down || row.snapshot.uploadLimit != own.up {
                Task { await app.engine.setLimits([id], download: own.down, upload: own.up) }
            }
        }
        for id in managedNow where !balanced.contains(id) { rememberUserLimits(id) }
        balanced = managedNow
        for id in managedNow {
            guard let row = app.store.rows[id], let l = result.limits[id] else { continue }
            if row.snapshot.downloadLimit != l.down || row.snapshot.uploadLimit != l.up {
                Task { await app.engine.setLimits([id], download: l.down, upload: l.up, persist: false) }
            }
        }
    }

    /// The user's own limits for a torrent. Torrents from before 2.5 kept them only in the
    /// engine, which is still right as long as the balancer hasn't touched them.
    func userLimits(_ row: TorrentRow) -> (down: Int, up: Int) {
        let meta = app.userMetadata[row.id]
        if let d = meta?.downloadLimit, let u = meta?.uploadLimit { return (d, u) }
        if balanced.contains(row.id) || row.groupID != nil { return (meta?.downloadLimit ?? 0, meta?.uploadLimit ?? 0) }
        return (row.snapshot.downloadLimit, row.snapshot.uploadLimit)
    }

    /// Saves a torrent's own limits before the balancer first changes them.
    private func rememberUserLimits(_ id: TorrentID) {
        guard let row = app.store.rows[id], app.userMetadata[id]?.downloadLimit == nil else { return }
        let own = row.groupID == nil ? (row.snapshot.downloadLimit, row.snapshot.uploadLimit) : (0, 0)
        app.updateMetadata([id]) { $0.downloadLimit = own.0; $0.uploadLimit = own.1 }
    }

    // MARK: Blocklist

    func reloadBlocklist(download: Bool) async {
        var settings = app.settings.blocklist
        guard settings.isEnabled else {
            await app.engine.setIPFilter(v4: Data(), v6: Data())
            return
        }
        let cache = app.environment.stateDirectory.appendingPathComponent("blocklist.cache")
        do {
            let result: BlocklistLoader.Result
            if download, let url = URL(string: settings.urlString), !settings.urlString.isEmpty {
                result = try await BlocklistLoader.download(from: url)
            } else if let key = settings.fileBookmark, let url = try? await app.bookmarks.access(key) {
                result = try await Task.detached { try BlocklistLoader.parse(fileAt: url) }.value
            } else if FileManager.default.fileExists(atPath: cache.path) {
                result = try await Task.detached { try BlocklistLoader.parse(fileAt: cache) }.value
            } else if let url = URL(string: settings.urlString), !settings.urlString.isEmpty {
                result = try await BlocklistLoader.download(from: url)
            } else {
                return
            }
            await app.engine.setIPFilter(v4: result.v4, v6: result.v6)
            settings.ruleCount = result.ruleCount
            settings.lastUpdated = result.loadedAt
            settings.lastError = nil
        } catch {
            settings.lastError = error.localizedDescription
        }
        app.settings.blocklist = settings
    }

    // MARK: Lifecycle hooks

    func torrentAdded(_ id: TorrentID) {
        if app.store.rows[id]?.snapshot.hasMetadata ?? true { markPartFiles(id) }
        runScript(event: .added, id: id)
    }

    func metadataArrived(_ id: TorrentID) {
        markPartFiles(id)
        // A magnet link's file names are known only now; file rules can label it at this point.
        if (app.userMetadata[id]?.labelIDs ?? []).isEmpty, !app.settings.autoLabelRules.isEmpty {
            Task {
                guard let meta = await app.engine.metadata(id) else { return }
                let trackers = (await app.engine.trackers(id) ?? []).map(\.url)
                let subject = AutoLabelRule.Subject(name: meta.name, trackers: trackers, files: meta.files.map(\.path))
                if let label = AutoLabelRule.label(for: subject, rules: app.settings.autoLabelRules, knownLabels: Set(app.settings.labels.map(\.id))) {
                    app.setLabel(label, [id], exclusive: true)
                }
            }
        }
        guard app.settings.inspectBeforeAdding else { return }
        Task {
            guard let meta = await app.engine.metadata(id) else { return }
            let report = SecurityInspector.inspect(files: meta.files)
            if report.hasWarnings, let top = report.findings.first {
                app.showBanner(Banner(id: "security-\(id.rawValue)", kind: .warning,
                                      title: String(localized: "Review “\(meta.name)”"),
                                      message: top.title + ". " + SecurityReport.disclaimer,
                                      actions: [Banner.Action(title: String(localized: "Show"), id: "select:\(id.rawValue)")]))
            }
        }
    }

    func torrentFinished(_ id: TorrentID) {
        guard let row = app.store.rows[id], !(app.userMetadata[id]?.completionHandled ?? false) else { return }
        app.updateMetadata([id]) { $0.completionHandled = true }
        let name = row.name
        let actions = app.settings.completionActions
        unmarkPartFiles(id)
        if app.settings.notifyOnCompletion {
            app.notifications.post(title: String(localized: "Download complete"), body: name, torrent: id,
                                   silent: app.settings.downloadFinishedSound != nil)
        }
        app.notifications.play(sound: app.settings.downloadFinishedSound)
        app.noteFinishedDownload(id)
        if actions.revealInFinder { app.revealInFinder([id]) }
        if let label = actions.applyLabel { app.setLabel(label, [id], exclusive: false) }
        if actions.stopSeeding { app.pause([id]); app.policyStopped.insert(id) }
        if let key = actions.moveToBookmark {
            app.updateMetadata([id]) { $0.finalSavePath = nil }
            Task { if let url = try? await app.bookmarks.access(key) { await app.engine.moveStorage([id], to: url.path) } }
        } else {
            moveOutOfIncompleteFolder(id)
        }
        if let appKey = actions.openWithAppBookmark, let content = app.contentURL(id) {
            Task {
                guard let appURL = try? await app.bookmarks.access(appKey) else { return }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                _ = try? await NSWorkspace.shared.open([content], withApplicationAt: appURL, configuration: configuration)
            }
        }
        runScript(event: .completed, id: id)
        Task { await app.library.audit(AuditEntry(category: .automation, event: "completed", detail: name, succeeded: true)) }
    }

    /// A torrent reached its seeding goal (ratio, seeding time or idle limit).
    func seedingFinished(_ id: TorrentID, name: String) {
        if app.settings.notifyOnSeedingFinished {
            app.notifications.post(title: String(localized: "Seeding finished"), body: name, torrent: id,
                                   silent: app.settings.seedingFinishedSound != nil)
        }
        app.notifications.play(sound: app.settings.seedingFinishedSound)
        runScript(event: .seedingFinished, id: id)
        Task { await app.library.audit(AuditEntry(category: .automation, event: "seeding-finished", detail: name, succeeded: true)) }
    }

    func fileCompleted(_ id: TorrentID, index: Int) {
        partFileCompleted(id, index: index)
        guard app.settings.quarantineDownloads else { return }
        Task {
            guard let path = await app.engine.filePath(id, index: index),
                  let save = app.store.rows[id]?.snapshot.savePath else { return }
            let url = URL(fileURLWithPath: save).appendingPathComponent(path)
            Quarantine.mark(url, torrentName: app.name(of: id))
        }
    }

    func fileError(_ id: TorrentID, message: String, path: String?, code: Int) {
        let name = app.name(of: id)
        var title = String(localized: "Problem writing “\(name)”")
        var detail = message
        var actions: [Banner.Action] = []
        switch code {
        case Int(ENOSPC):
            title = String(localized: "The disk is full")
            detail = String(localized: "“\(name)” was stopped because there’s no space left. Free up space, then resume it.")
            actions = [Banner.Action(title: String(localized: "Resume"), id: "resume:\(id.rawValue)")]
        case Int(EACCES), Int(EPERM):
            title = String(localized: "Torrentia can’t write to the download folder")
            detail = String(localized: "Access to the folder for “\(name)” was denied. Choose the folder again to grant access.")
            actions = [Banner.Action(title: String(localized: "Choose Folder…"), id: "choose-folder")]
        case Int(ENOENT) where (path ?? "").hasPrefix("/Volumes/"):
            title = String(localized: "The drive for “\(name)” is unavailable")
            detail = String(localized: "Reconnect the drive; nothing was deleted.")
        default: break
        }
        reportError(id, title: title, message: detail, actions: actions)
    }

    func torrentError(_ id: TorrentID, message: String) {
        reportError(id, title: String(localized: "“\(app.name(of: id))” stopped with an error"), message: message,
                    actions: [Banner.Action(title: String(localized: "Show"), id: "select:\(id.rawValue)")])
    }

    private func reportError(_ id: TorrentID, title: String, message: String, actions: [Banner.Action]) {
        // At most one banner per torrent per minute, so a failing disk doesn't flood the UI.
        let now = Date()
        if let last = errorBannerTimes[id], now.timeIntervalSince(last) < 60 { return }
        errorBannerTimes[id] = now
        app.showBanner(Banner(id: "error-\(id.rawValue)", kind: .error, title: title, message: message, actions: actions))
        if app.settings.notifyOnError { app.notifications.post(title: title, body: message, torrent: id) }
        runScript(event: .error, id: id)
        Task { await app.log.append("error", "\(title): \(message)") }
    }

    private static let trashLog = Logger(subsystem: "com.macloving.torrentia", category: "removal")

    /// Moves removed torrents' data to the Trash (recoverable) rather than deleting it.
    func moveToTrash(_ urls: [URL]) {
        Task {
            for url in urls {
                await app.bookmarks.accessCovering(path: url.path)
                do {
                    var trashed: NSURL?
                    try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
                    Self.trashLog.notice("Moved “\(url.lastPathComponent, privacy: .public)” to the Trash (\((trashed as URL?)?.deletingLastPathComponent().lastPathComponent ?? "?", privacy: .public))")
                } catch {
                    app.showBanner(Banner(id: "trash-\(url.path)", kind: .error, title: String(localized: "Couldn’t move data to the Trash"),
                                          message: String(localized: "“\(url.lastPathComponent)” is still on disk. \(error.localizedDescription)")))
                }
            }
        }
    }

    // MARK: User scripts (advanced, off by default)

    private func runScript(event: AppSettings.CompletionActionSettings.ScriptEvent, id: TorrentID) {
        let actions = app.settings.completionActions
        guard actions.scriptsEnabled, actions.scriptEvents.contains(event), let name = actions.scriptName,
              let directory = app.environment.applicationScriptsDirectory, let row = app.store.rows[id] else { return }
        let payload = ScriptPayload(event: event.rawValue, torrentID: id.rawValue, name: row.name, savePath: row.snapshot.savePath,
                                    sizeBytes: row.snapshot.wantedBytes, labels: app.settings.labels.filter { row.labelIDs.contains($0.id) }.map(\.name))
        UserScriptRunner.run(scriptNamed: name, in: directory, event: event.rawValue, torrentID: id.rawValue, payload: payload) { [weak self] result in
            Task { @MainActor in
                await self?.app.library.audit(AuditEntry(category: .automation, event: "script-\(event.rawValue)",
                                                         detail: "\(name): \(result)", succeeded: result == "ok"))
            }
        }
    }
}

/// Structured data passed to user scripts on standard input as JSON. Torrent metadata is
/// data, never code: it is not interpolated into a shell command line.
struct ScriptPayload: Codable, Sendable {
    var event: String
    var torrentID: String
    var name: String
    var savePath: String
    var sizeBytes: Int64
    var labels: [String]
}

/// Runs scripts from the app-specific Application Scripts folder through NSUserUnixTask,
/// the sandbox-compatible mechanism. Arguments are passed as argv (no shell), and details
/// arrive as JSON on stdin.
enum UserScriptRunner {
    static func availableScripts(in directory: URL) -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return items.filter { !$0.hasPrefix(".") }.sorted()
    }

    static func run(scriptNamed name: String, in directory: URL, event: String, torrentID: String, payload: ScriptPayload,
                    completion: @escaping @Sendable (String) -> Void) {
        // Only a plain file name inside the scripts folder is accepted.
        guard !name.contains("/"), !name.hasPrefix("."), name == (name as NSString).lastPathComponent else {
            completion("rejected script name"); return
        }
        let url = directory.appendingPathComponent(name)
        do {
            let task = try NSUserUnixTask(url: url)
            let input = Pipe()
            task.standardInput = input.fileHandleForReading
            let data = (try? JSONEncoder().encode(payload)) ?? Data()
            task.execute(withArguments: [event, torrentID]) { error in
                completion(error.map { $0.localizedDescription } ?? "ok")
            }
            input.fileHandleForWriting.write(data)
            try? input.fileHandleForWriting.close()
        } catch {
            completion(error.localizedDescription)
        }
    }
}

/// Adds origin information to macOS quarantine metadata for downloaded files. Files written
/// by sandboxed Torrentia are quarantined by the system already; this never removes it.
enum Quarantine {
    static func mark(_ url: URL, torrentName: String) {
        var values = URLResourceValues()
        var props = (try? url.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties ?? [:]
        if props[kLSQuarantineAgentNameKey as String] == nil { props[kLSQuarantineAgentNameKey as String] = "Torrentia" }
        if props[kLSQuarantineTypeKey as String] == nil { props[kLSQuarantineTypeKey as String] = kLSQuarantineTypeOtherDownload as String }
        values.quarantineProperties = props
        var target = url
        try? target.setResourceValues(values)
    }
}
