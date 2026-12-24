import Foundation
import os
import TorrentEngineBridge
import TorrentiaDomain
import TorrentiaPersistence

/// Swift-concurrency façade over one libtorrent session.
///
/// * Runs entirely off the main actor. The bridge's alert thread only enqueues raw events;
///   this actor converts them, persists resume data, and republishes immutable snapshots.
/// * Resume data is saved promptly after meaningful changes (debounced by 2 s), every five
///   minutes for torrents libtorrent reports as modified, and completely on `stop()`.
/// * Statuses for torrents that are no longer in the library are dropped, so a removal
///   racing an update never resurrects a row.
public actor TorrentEngine {
    public nonisolated let events: AsyncStream<EngineEvent>
    private nonisolated let eventSink: AsyncStream<EngineEvent>.Continuation

    private let resumeStore: ResumeDataStore
    private let appVersion: SemanticVersion
    private var configuration: EngineConfiguration
    private var proxyPassword: String?
    private var listenPort: Int = 0

    private var session: TEBSession?
    private var rawContinuation: AsyncStream<[TEBEvent]>.Continuation?
    private var consumer: Task<Void, Never>?
    private var periodicSaver: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?

    private var known = Set<TorrentID>()
    private var snapshots: [TorrentID: TorrentSnapshot] = [:]
    private var listen = ListenStatus()
    private var lastCounters: [String: Int64] = [:]
    private var lastCountersDate: Date?
    private var sessionSnapshot = SessionSnapshot()

    // Resume-data bookkeeping: outstanding requests per torrent, and waiters for "all done".
    private var outstandingResume: [TorrentID: Int] = [:]
    private var resumeWaiters: [CheckedContinuation<Void, Never>] = []
    private var dirty = Set<TorrentID>()
    private var lastForcedAnnounce: [TorrentID: Date] = [:]

    private static let log = Logger(subsystem: "com.macloving.torrentia", category: "engine")
    public static let periodicResumeInterval: Duration = .seconds(300)
    public static let resumeDebounce: Duration = .seconds(2)

    public init(resumeStore: ResumeDataStore, configuration: EngineConfiguration, appVersion: SemanticVersion) {
        self.resumeStore = resumeStore
        self.configuration = configuration
        self.appVersion = appVersion
        (events, eventSink) = AsyncStream.makeStream(of: EngineEvent.self, bufferingPolicy: .unbounded)   // lifecycle events (removed, finished, moved) must never be dropped
    }

    public var isRunning: Bool { session != nil }
    public var currentConfiguration: EngineConfiguration { configuration }
    public var currentListenStatus: ListenStatus { listen }

    // MARK: - Lifecycle

    /// Starts the session and restores every stored torrent. Never runs on the main actor.
    public func start(listenPort requestedPort: Int, proxyPassword: String? = nil) async throws -> EngineStartReport {
        guard session == nil else { throw EngineError.failed("already running") }
        self.proxyPassword = proxyPassword
        listenPort = requestedPort
        listen = ListenStatus()
        listen.listenPort = requestedPort
        listen.upnp = configuration.enableUPnP ? .pending : .disabled
        listen.natpmp = configuration.enableNATPMP ? .pending : .disabled

        var recoveries: [RecoveryEvent] = []
        let stateResult = await resumeStore.loadSessionState()
        if let recovery = stateResult.recovery { recoveries.append(recovery) }

        let settings = EngineSettingsMapper.settings(for: configuration, listenPort: requestedPort,
                                                     appVersion: appVersion, proxyPassword: proxyPassword)
        let backend: TEBDiskBackend = configuration.diskBackend == .mmap ? .mmap : .pread
        let s: TEBSession
        do {
            s = try TEBSession(settings: settings as [String: Any], sessionState: stateResult.data, diskBackend: backend)
        } catch {
            throw EngineError(error)
        }

        let (raw, rawContinuation) = AsyncStream.makeStream(of: [TEBEvent].self, bufferingPolicy: .unbounded)
        self.rawContinuation = rawContinuation
        s.startEventDelivery { batch in rawContinuation.yield(batch) }
        s.setRateLimitsApplyToLocalPeers(configuration.limitLocalPeers)
        session = s
        consumer = Task { [weak self] in
            for await batch in raw {
                await self?.handle(batch)
            }
        }

        // Restore the library.
        let stored = await resumeStore.loadAll()
        recoveries.append(contentsOf: stored.recoveries)
        var failures: [(TorrentID, String)] = []
        var restored = 0
        for entry in stored.entries {
            if tryRestore(entry.data, expected: entry.id, session: s) {
                restored += 1
                continue
            }
            // libtorrent rejected the primary copy: preserve it and try the last-known-good backup.
            let recovered = await resumeStore.recoverFromBackup(entry.id)
            recoveries.append(recovered.recovery)
            if let backup = recovered.data, tryRestore(backup, expected: entry.id, session: s) {
                restored += 1
            } else {
                failures.append((entry.id, String(localized: "Saved state for this torrent was damaged and has been preserved for diagnosis. Add the torrent again to resume it; downloaded data was not touched.")))
            }
        }

        startPeriodicSaver()
        Self.log.info("Engine started with \(restored) torrents, \(failures.count) failures")
        return EngineStartReport(restoredCount: restored, failures: failures, recoveries: recoveries, listenPort: requestedPort)
    }

    private func tryRestore(_ data: Data, expected: TorrentID, session s: TEBSession) -> Bool {
        let params = TEBAddTorrentParams()
        params.resumeData = data
        do {
            let raw = try s.addTorrent(params)
            if let id = TorrentID(raw) { known.insert(id) }
            return true
        } catch {
            let engineError = EngineError(error)
            if case .duplicate(let existing) = engineError { known.insert(existing); return true }
            Self.log.error("Resume data for \(expected.short, privacy: .public) rejected: \(engineError.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Flushes resume data and session state, then tears the session down.
    /// Waits at most `timeout` seconds for resume data and `timeout` for tracker goodbyes.
    public func stop(timeout: TimeInterval = 5) async {
        guard let s = session else { return }
        periodicSaver?.cancel(); periodicSaver = nil
        debounceTask?.cancel(); debounceTask = nil

        for id in known where s.requestResumeData(id.rawValue, onlyIfModified: true) {
            outstandingResume[id, default: 0] += 1
        }
        await waitForOutstandingResume(timeout: timeout)
        if let state = s.sessionStateData() {
            try? await resumeStore.saveSessionState(state)
        }
        await resumeStore.waitForPendingWrites()

        session = nil
        rawContinuation?.finish()
        rawContinuation = nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                s.stop(withTimeout: min(timeout, 5))
                continuation.resume()
            }
        }
        consumer?.cancel()
        consumer = nil
        known.removeAll()
        snapshots.removeAll()
        outstandingResume.removeAll()
        let waiters = resumeWaiters
        resumeWaiters.removeAll()
        waiters.forEach { $0.resume() }
        Self.log.info("Engine stopped")
    }

    private func waitForOutstandingResume(timeout: TimeInterval) async {
        if outstandingResume.isEmpty { return }
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            await self?.releaseResumeWaiters()
        }
        await withCheckedContinuation { resumeWaiters.append($0) }
        deadline.cancel()
    }

    private func releaseResumeWaiters() {
        let waiters = resumeWaiters
        resumeWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func resumeResponse(for id: TorrentID) {
        if let n = outstandingResume[id] {
            if n <= 1 { outstandingResume.removeValue(forKey: id) } else { outstandingResume[id] = n - 1 }
        }
        if outstandingResume.isEmpty { releaseResumeWaiters() }
    }

    private func startPeriodicSaver() {
        periodicSaver = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: TorrentEngine.periodicResumeInterval)
                if Task.isCancelled { break }
                await self?.saveModifiedResumeData()
            }
        }
    }

    /// Requests resume data for every torrent libtorrent considers modified.
    public func saveModifiedResumeData() async {
        guard let s = session else { return }
        for id in known where s.requestResumeData(id.rawValue, onlyIfModified: true) {
            outstandingResume[id, default: 0] += 1
        }
        if let state = s.sessionStateData() { try? await resumeStore.saveSessionState(state) }
    }

    /// Persists state for a torrent soon (debounced), after a meaningful change.
    private func markDirty(_ id: TorrentID) {
        dirty.insert(id)
        guard debounceTask == nil else { return }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: TorrentEngine.resumeDebounce)
            await self?.flushDirty()
        }
    }

    private func flushDirty() {
        debounceTask = nil
        guard let s = session else { return }
        for id in dirty where known.contains(id) && s.requestResumeData(id.rawValue, onlyIfModified: false) {
            outstandingResume[id, default: 0] += 1
        }
        dirty.removeAll()
    }

    // MARK: - Event handling

    private func handle(_ batch: [TEBEvent]) async {
        for e in batch {
            let id = e.torrentID.flatMap(TorrentID.init)
            switch e.type {
            case .stateUpdate:
                let now = Date()
                var changed: [TorrentSnapshot] = []
                changed.reserveCapacity(e.statuses?.count ?? 0)
                for status in e.statuses ?? [] {
                    guard let snap = BridgeMapping.snapshot(status, now: now), known.contains(snap.id) else { continue }
                    if snapshots[snap.id] != snap {
                        snapshots[snap.id] = snap
                        changed.append(snap)
                    }
                }
                if !changed.isEmpty { eventSink.yield(.statuses(changed)) }

            case .resumeDataSaved:
                guard let id else { continue }
                if known.contains(id), let data = e.data {
                    do { try await resumeStore.save(data, for: id) }
                    catch { Self.log.error("Couldn't save resume data: \(error.localizedDescription, privacy: .public)") }
                }
                resumeResponse(for: id)

            case .resumeDataFailed:
                if let id { resumeResponse(for: id) }

            case .torrentRemoved:
                guard let id else { continue }
                known.remove(id)
                snapshots.removeValue(forKey: id)
                dirty.remove(id)
                await resumeStore.remove(id)
                outstandingResume.removeValue(forKey: id)
                if outstandingResume.isEmpty { releaseResumeWaiters() }
                eventSink.yield(.removed(id))

            case .metadataReceived:
                guard let id else { continue }
                markDirty(id)
                eventSink.yield(.metadataReceived(id))

            case .torrentFinished:
                guard let id else { continue }
                markDirty(id)
                eventSink.yield(.finished(id))

            case .torrentPaused, .torrentResumed, .torrentChecked:
                if let id { markDirty(id) }

            case .storageMoved:
                guard let id else { continue }
                markDirty(id)
                eventSink.yield(.storageMoved(id, path: e.detail ?? ""))

            case .storageMoveFailed:
                if let id { eventSink.yield(.storageMoveFailed(id, message: e.message ?? "")) }

            case .fileRenamed:
                guard let id else { continue }
                markDirty(id)
                eventSink.yield(.fileRenamed(id, index: Int(e.number), name: e.detail ?? ""))

            case .fileRenameFailed:
                if let id { eventSink.yield(.fileRenameFailed(id, index: Int(e.number), message: e.message ?? "")) }

            case .fileCompleted:
                if let id { eventSink.yield(.fileCompleted(id, fileIndex: Int(e.number))) }

            case .fileError:
                if let id { eventSink.yield(.fileError(id, message: e.message ?? "", path: e.detail, code: Int(e.number))) }

            case .torrentError:
                if let id { eventSink.yield(.torrentError(id, message: e.message ?? "")) }

            case .fastResumeRejected:
                if let id { eventSink.yield(.resumeRejected(id, message: e.message ?? "")) }

            case .trackerError, .trackerWarning:
                if let id {
                    eventSink.yield(.trackerProblem(id, url: e.detail ?? "", message: e.message ?? "",
                                                    isWarning: e.type == .trackerWarning))
                }

            case .hashFailed:
                if let id { eventSink.yield(.hashFailed(id, piece: Int(e.number))) }

            case .sessionStats:
                updateSessionStats(e.counters ?? [:])

            case .listenSucceeded:
                let endpoint = "\(e.detail ?? "?"):\(e.number) (\(e.message ?? "TCP"))"
                if !listen.listeningEndpoints.contains(endpoint) { listen.listeningEndpoints.append(endpoint) }
                listen.listenPort = Int(e.number)
                eventSink.yield(.listen(listen))

            case .listenFailed:
                listen.listenErrors.append("\(e.detail ?? ""): \(e.message ?? "")")
                listen.listenErrors = Array(listen.listenErrors.suffix(10))
                eventSink.yield(.listen(listen))

            case .portMapped:
                let state = ListenStatus.MappingState.mapped(externalPort: Int(e.number), transport: e.message ?? "TCP")
                if e.detail == "UPnP" { listen.upnp = state } else { listen.natpmp = state }
                eventSink.yield(.listen(listen))

            case .portMapFailed:
                let state = ListenStatus.MappingState.failed(e.message ?? "")
                if e.detail == "UPnP" { listen.upnp = state } else { listen.natpmp = state }
                eventSink.yield(.listen(listen))

            case .externalAddress:
                listen.externalAddress = e.detail
                eventSink.yield(.listen(listen))

            case .performanceWarning:
                eventSink.yield(.performanceWarning(e.message ?? ""))

            case .sessionError:
                eventSink.yield(.sessionError(e.message ?? ""))

            case .torrentAdded, .torrentDeleted, .torrentDeleteFailed, .metadataFailed, .trackerReply, .alertsDropped:
                break

            @unknown default:
                break
            }
        }
    }

    private func updateSessionStats(_ counters: [String: NSNumber]) {
        let now = Date()
        var values: [String: Int64] = [:]
        for (k, v) in counters { values[k] = v.int64Value }
        var snap = sessionSnapshot
        if let previous = lastCountersDate {
            let dt = max(0.001, now.timeIntervalSince(previous))
            func rate(_ key: String) -> Int64 {
                guard let a = values[key], let b = lastCounters[key], a >= b else { return 0 }
                return Int64(Double(a - b) / dt)
            }
            snap.payloadDownloadRate = rate("net.recv_payload_bytes")
            snap.payloadUploadRate = rate("net.sent_payload_bytes")
            snap.downloadRate = rate("net.recv_bytes")
            snap.uploadRate = rate("net.sent_bytes")
        }
        snap.sessionDownloaded = values["net.recv_payload_bytes"] ?? 0
        snap.sessionUploaded = values["net.sent_payload_bytes"] ?? 0
        snap.dhtNodes = Int(values["dht.dht_nodes"] ?? 0)
        snap.isDHTEnabled = configuration.enableDHT
        snap.hasIncomingConnections = (values["net.has_incoming_connections"] ?? 0) > 0
        snap.connectedPeers = Int(values["peer.num_peers_connected"] ?? 0)
        snap.diskQueuedBytes = values["disk.queued_disk_bytes"] ?? 0
        snap.listenPort = listen.listenPort
        snap.isListening = session?.isListening ?? false
        snap.isPaused = session?.isSessionPaused ?? false
        listen.incomingConnectionsObserved = Int(values["peer.incoming_connections"] ?? 0)
        lastCounters = values
        lastCountersDate = now
        sessionSnapshot = snap
        eventSink.yield(.session(snap))
    }

    // MARK: - Refresh

    /// Asks libtorrent for changed statuses and session counters. The UI calls this at an
    /// adaptive rate; results arrive as `.statuses` and `.session` events.
    public func refresh(includeSessionStats: Bool = true) {
        guard let s = session else { return }
        s.postTorrentUpdates()
        if includeSessionStats { s.postStats() }
    }

    /// Complete current list (used at launch and after large changes).
    public func allSnapshots() -> [TorrentSnapshot] {
        guard let s = session else { return [] }
        let now = Date()
        let list = s.allStatuses().compactMap { BridgeMapping.snapshot($0, now: now) }.filter { known.contains($0.id) }
        for snap in list { snapshots[snap.id] = snap }
        return list
    }

    public func snapshot(_ id: TorrentID) -> TorrentSnapshot? {
        guard let s = session, let status = s.status(forTorrent: id.rawValue) else { return nil }
        return BridgeMapping.snapshot(status)
    }

    public var torrentIDs: Set<TorrentID> { known }

    // MARK: - Configuration

    public func apply(_ newConfiguration: EngineConfiguration, listenPort newPort: Int? = nil, proxyPassword newPassword: String?? = nil) {
        let pexChanged = newConfiguration.enablePEX != configuration.enablePEX
        configuration = newConfiguration
        if let newPort { listenPort = newPort }
        if let newPassword { proxyPassword = newPassword }
        guard let s = session else { return }
        let settings = EngineSettingsMapper.settings(for: configuration, listenPort: listenPort,
                                                     appVersion: appVersion, proxyPassword: proxyPassword)
        let unknown = s.applySettings(settings as [String: Any])
        s.setRateLimitsApplyToLocalPeers(configuration.limitLocalPeers)
        if !unknown.isEmpty { Self.log.error("Unknown libtorrent settings: \(unknown.joined(separator: ","), privacy: .public)") }
        listen.upnp = configuration.enableUPnP ? (listen.upnp == .disabled ? .pending : listen.upnp) : .disabled
        listen.natpmp = configuration.enableNATPMP ? (listen.natpmp == .disabled ? .pending : listen.natpmp) : .disabled
        if pexChanged {
            for id in known { s.setPeerExchangeEnabled(configuration.enablePEX, torrent: id.rawValue) }
        }
    }

    public func setSessionPaused(_ paused: Bool) {
        guard let s = session else { return }
        if paused { s.pause() } else { s.resumeSession() }
    }

    public var isSessionPaused: Bool { session?.isSessionPaused ?? false }

    public func setIPFilter(v4: Data, v6: Data) {
        session?.setIPFilterIPv4(v4, iPv6: v6)
    }

    // MARK: - Adding and removing

    @discardableResult
    public func add(_ source: AddSource, options: AddTorrentOptions) throws -> TorrentID {
        guard let s = session else { throw EngineError.notRunning }
        let params = TEBAddTorrentParams()
        switch source {
        case .torrentFile(let data): params.torrentData = data
        case .magnet(let uri): params.magnetURI = uri
        }
        params.savePath = options.savePath
        params.paused = options.startMode == .paused
        // A paused, auto-managed torrent is merely "queued" and the queue would start it;
        // "add paused" means stopped until the user starts it.
        params.autoManaged = options.startMode != .paused
        params.sequential = options.startMode == .sequential
        params.filePriorities = options.filePriorities?.map { NSNumber(value: $0.rawValue) }
        params.extraTrackers = options.extraTrackers
        params.downloadLimit = Int32(clamping: options.downloadLimit)
        params.uploadLimit = Int32(clamping: options.uploadLimit)
        params.maxConnections = Int32(clamping: configuration.maxConnectionsPerTorrent)
        params.maxUploads = Int32(clamping: configuration.uploadSlotsPerTorrent)
        params.disablePEX = !configuration.enablePEX
        params.preallocate = configuration.preallocateFiles
        do {
            let raw = try s.addTorrent(params)
            guard let id = TorrentID(raw) else { throw EngineError.failed("Engine returned an invalid identifier") }
            known.insert(id)
            markDirty(id)
            eventSink.yield(.added(id))
            return id
        } catch let error as EngineError {
            throw error
        } catch {
            throw EngineError(error)
        }
    }

    /// Removes torrents from the session. Downloaded data is never deleted here; the app
    /// moves it to the Trash after the `.removed` event, when libtorrent has closed the files.
    public func remove(_ ids: [TorrentID]) {
        guard let s = session else { return }
        for id in ids {
            _ = try? s.removeTorrent(id.rawValue, deleteFiles: false)
        }
    }

    // MARK: - Commands

    public func pause(_ ids: [TorrentID]) { forEach(ids) { $0.pauseTorrent($1) } }
    public func resume(_ ids: [TorrentID]) {
        forEach(ids) { $0.resumeTorrent($1) }
        reannounceIfIsolated(ids)
    }

    public func forceStart(_ ids: [TorrentID]) {
        forEach(ids) { $0.forceStartTorrent($1) }
        reannounceIfIsolated(ids)
    }

    /// After a pause libtorrent waits for the tracker's next scheduled announce (at least
    /// `min_announce_interval`, five minutes) before finding peers again. A resumed torrent
    /// with no peers announces right away instead, at most once a minute.
    private func reannounceIfIsolated(_ ids: [TorrentID]) {
        guard let s = session else { return }
        let now = Date()
        for id in ids where known.contains(id) && (snapshots[id]?.connectedPeers ?? 0) == 0 {
            if let last = lastForcedAnnounce[id], now.timeIntervalSince(last) < 60 { continue }
            lastForcedAnnounce[id] = now
            s.forceReannounce(id.rawValue)
        }
    }
    public func recheck(_ ids: [TorrentID]) { forEach(ids) { $0.forceRecheck($1) } }
    public func reannounce(_ ids: [TorrentID]) { forEach(ids) { $0.forceReannounce($1) } }
    public func clearErrors(_ ids: [TorrentID]) { forEach(ids) { $0.clearError($1) } }

    public func setSequential(_ ids: [TorrentID], _ on: Bool) {
        forEach(ids) { $0.setSequential(on, torrent: $1) }
        ids.forEach(markDirty)
    }

    /// `persist` is false for limits the bandwidth balancer adjusts every few seconds: rewriting
    /// each torrent's resume file for them would keep the disk busy for nothing.
    public func setLimits(_ ids: [TorrentID], download: Int, upload: Int, persist: Bool = true) {
        forEach(ids) { $0.setDownloadLimit(Int32(clamping: download), uploadLimit: Int32(clamping: upload), torrent: $1) }
        if persist { ids.forEach(markDirty) }
    }

    public func setPeerLimits(_ ids: [TorrentID], connections: Int, uploads: Int) {
        forEach(ids) { $0.setMaxConnections(Int32(clamping: connections), maxUploads: Int32(clamping: uploads), torrent: $1) }
        ids.forEach(markDirty)
    }

    public func moveStorage(_ ids: [TorrentID], to path: String) {
        forEach(ids) { $0.moveStorage($1, toPath: path) }
    }

    /// Points torrents at a folder that already holds their data, without moving anything;
    /// the engine then checks what it finds there.
    public func locateStorage(_ ids: [TorrentID], at path: String) {
        forEach(ids) { $0.locateStorage($1, atPath: path) }
        ids.forEach(markDirty)
    }

    /// The torrent as a .torrent file (current trackers and web seeds included).
    public func torrentFile(_ id: TorrentID) async -> Data? {
        let resume = await resumeStore.load(id)
        return session?.torrentFile(forTorrent: id.rawValue, resumeData: resume)
    }

    public func pauseAll() { forEach(Array(known)) { $0.pauseTorrent($1) } }
    public func resumeAll() { forEach(Array(known)) { $0.resumeTorrent($1) } }

    public func move(_ ids: [TorrentID], _ move: QueueMove) {
        guard let s = session else { return }
        let queued = snapshots.values.filter { $0.queuePosition >= 0 }.sorted { $0.queuePosition < $1.queuePosition }.map(\.id)
        let finalOrder = QueuePlanner.simulate(move, selected: Set(ids), queue: queued)
        guard finalOrder != queued else { return }
        for (position, id) in finalOrder.enumerated() where !queued.indices.contains(position) || queued[position] != id {
            s.setQueuePosition(Int32(position), torrent: id.rawValue)
        }
        ids.forEach(markDirty)
    }

    private func forEach(_ ids: [TorrentID], _ body: (TEBSession, String) -> Void) {
        guard let s = session else { return }
        for id in ids where known.contains(id) { body(s, id.rawValue) }
    }

    // MARK: - Files

    public func metadata(_ id: TorrentID) -> TorrentMetadata? {
        guard let m = session?.metadata(forTorrent: id.rawValue) else { return nil }
        return BridgeMapping.metadata(m)
    }

    public func files(_ id: TorrentID) -> [FileStatus]? {
        session?.fileStatuses(forTorrent: id.rawValue)?.map(BridgeMapping.fileStatus)
    }

    /// Where one file currently is, relative to the save path. Much cheaper than `files(_:)`,
    /// which describes every file in the torrent.
    public func filePath(_ id: TorrentID, index: Int) -> String? {
        session?.path(ofFile: index, torrent: id.rawValue)
    }

    public func setFilePriority(_ id: TorrentID, indexes: IndexSet, priority: FilePriority) {
        session?.setPriority(Int32(priority.rawValue), forFileIndexes: indexes, torrent: id.rawValue)
        markDirty(id)
    }

    public func setFilePriorities(_ id: TorrentID, _ priorities: [FilePriority]) {
        session?.setFilePriorities(priorities.map { NSNumber(value: $0.rawValue) }, torrent: id.rawValue)
        markDirty(id)
    }

    public func renameFile(_ id: TorrentID, index: Int, to newPath: String) {
        session?.renameFile(index, to: newPath, torrent: id.rawValue)
    }

    // MARK: - Pieces and streaming

    public func pieceMap(_ id: TorrentID) -> PieceMap? {
        guard let s = session, let states = s.pieceStates(forTorrent: id.rawValue) else { return nil }
        var bytes = [UInt8](states)
        let availability = [UInt8](s.pieceAvailability(forTorrent: id.rawValue) ?? Data())
        if availability.count == bytes.count {
            for i in bytes.indices where bytes[i] == PieceMap.State.missing.rawValue && availability[i] == 0 {
                bytes[i] = PieceMap.State.unavailable.rawValue
            }
        }
        var wanted = [Bool](repeating: true, count: bytes.count)
        if let files = s.fileStatuses(forTorrent: id.rawValue), files.contains(where: { $0.priority == 0 }) {
            wanted = [Bool](repeating: false, count: bytes.count)
            for f in files where f.priority > 0 && f.size > 0 {
                for p in Int(f.firstPiece)...Int(f.lastPiece) where p < wanted.count { wanted[p] = true }
            }
        }
        return PieceMap(states: bytes, availability: availability, wanted: wanted, pieceLength: snapshots[id]?.pieceLength ?? 0)
    }

    public func pieceRange(_ id: TorrentID, file: Int, offset: Int64, length: Int64) -> ClosedRange<Int>? {
        var first: Int32 = 0, last: Int32 = 0
        guard session?.pieceRange(forFile: file, offset: offset, length: length, torrent: id.rawValue,
                                  first: &first, last: &last) == true else { return nil }
        return Int(first)...Int(last)
    }

    public func havePieces(_ id: TorrentID, _ range: ClosedRange<Int>) -> Bool {
        session?.havePieces(from: Int32(range.lowerBound), through: Int32(range.upperBound), torrent: id.rawValue) ?? false
    }

    /// Asks libtorrent to fetch `pieces` in order with tight deadlines (streaming preview).
    public func prioritizeForStreaming(_ id: TorrentID, pieces: [Int], firstDeadlineMilliseconds: Int = 0, stepMilliseconds: Int = 150) {
        session?.setPieceDeadlines(pieces.map { NSNumber(value: $0) }, startingMilliseconds: Int32(firstDeadlineMilliseconds),
                                   step: Int32(stepMilliseconds), torrent: id.rawValue)
    }

    public func clearStreamingDeadlines(_ id: TorrentID) {
        session?.clearPieceDeadlines(id.rawValue)
    }

    public func setPiecePriority(_ id: TorrentID, pieces: [Int], priority: Int) {
        session?.setPiecePriority(Int32(priority), pieces: pieces.map { NSNumber(value: $0) }, torrent: id.rawValue)
    }

    // MARK: - Peers, trackers, web seeds

    public func peers(_ id: TorrentID) -> [PeerSnapshot]? {
        session?.peers(forTorrent: id.rawValue)?.map(BridgeMapping.peer)
    }

    public func connectPeer(_ id: TorrentID, address: String, port: Int) {
        session?.connectPeer(address, port: Int32(port), torrent: id.rawValue)
    }

    public func trackers(_ id: TorrentID) -> [TrackerStatus]? {
        let now = Date()
        return session?.trackers(forTorrent: id.rawValue)?.map { BridgeMapping.tracker($0, now: now) }
    }

    public func replaceTrackers(_ id: TorrentID, _ trackers: [TrackerEntry]) {
        session?.replaceTrackers(trackers.map { TEBTrackerEntry(url: $0.url, tier: Int32($0.tier)) }, torrent: id.rawValue)
        markDirty(id)
    }

    public func webSeeds(_ id: TorrentID) -> [String] { session?.webSeeds(forTorrent: id.rawValue) ?? [] }
    public func addWebSeed(_ id: TorrentID, _ url: String) { session?.addWebSeed(url, torrent: id.rawValue); markDirty(id) }
    public func removeWebSeed(_ id: TorrentID, _ url: String) { session?.removeWebSeed(url, torrent: id.rawValue); markDirty(id) }
}
