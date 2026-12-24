import CryptoKit
import Foundation
import TorrentiaDomain

/// Transmission's remote-control protocol on POST /transmission/rpc, so the many Transmission
/// remote apps (and `transmission-remote`) can drive Torrentia. Written from the public spec;
/// no Transmission code is used.
///
/// Both request shapes are accepted: the classic `{"method": "torrent-get", "arguments": …}`
/// and the JSON-RPC 2.0 form from Transmission 4.1 (`{"jsonrpc": "2.0", "method":
/// "torrent_get", "params": …}`, snake_case keys).
///
/// Security: HTTP Basic sign-in with the Remote Access password (checked slowly, then cached
/// for a few minutes per exact credential), the same sign-in throttle as the browser remote,
/// and Transmission's X-Transmission-Session-Id check against cross-site requests. The
/// request handler's address, Host and Origin checks run before any of this.
actor TransmissionRPC {
    static let path = "/transmission/rpc"
    static let sessionHeader = "X-Transmission-Session-Id"
    static let rpcVersion = 17
    static let rpcVersionSemver = "5.3.0"
    static let speedBytes = 1000
    private static let credentialCacheLifetime: TimeInterval = 300

    private let credentials: RemoteCredentialManager
    private let dataSource: RemoteControlDataSource
    private let username: String
    let sessionID: String
    private let cacheSalt = SecureRandom.bytes(32)
    private var verified: [Data: (generation: Int, expires: Date)] = [:]
    private var throttle = LoginThrottle()
    private var numericIDs: [TorrentID: Int] = [:]
    private var torrentIDs: [Int: TorrentID] = [:]
    private var nextID = 1
    private var removed: [(id: Int, date: Date)] = []

    init(credentials: RemoteCredentialManager, dataSource: RemoteControlDataSource, username: String) {
        self.credentials = credentials
        self.dataSource = dataSource
        self.username = username
        sessionID = SecureRandom.token(byteCount: 24)
    }

    private var extended: RemoteControlExtendedDataSource? { dataSource as? RemoteControlExtendedDataSource }

    // MARK: HTTP

    /// Returns the response and, for the audit log, a short description of what happened.
    func handle(_ request: HTTPRequest, context: RemoteRequestContext) async -> (HTTPResponse, audit: (event: String, detail: String, ok: Bool)?) {
        guard request.method == "POST" || request.method == "GET" else {
            return (Self.plain(405, "Method not allowed.", headers: [("Allow", "POST")]), nil)
        }
        // 1. Sign-in.
        let address = context.remoteAddress.description
        if case .throttled(let retry) = throttle.check(address: address, now: context.now) {
            return (Self.plain(429, "Too many sign-in attempts.", headers: [("Retry-After", String(retry))]),
                    (RemoteAuditEvent.Name.throttled, "Transmission sign-in paused for \(retry)s", false))
        }
        guard let authorization = request.header("authorization") else {
            return (Self.unauthorized(), nil)
        }
        guard await isAuthorized(authorization, now: context.now) else {
            throttle.recordFailure(address: address, now: context.now)
            return (Self.unauthorized(), (RemoteAuditEvent.Name.loginFailure, "Transmission sign-in failed", false))
        }
        throttle.recordSuccess(address: address)

        // 2. Transmission's CSRF check: the client must echo the session id we hand out.
        guard let supplied = request.header(Self.sessionHeader.lowercased()), ConstantTime.equals(Array(supplied.utf8), Array(sessionID.utf8)) else {
            return (HTTPResponse(status: 409, headers: [(Self.sessionHeader, sessionID), ("Content-Type", "text/html; charset=utf-8")],
                                 body: Data("<h1>409: Conflict</h1><p>Your request had an invalid session id.</p>".utf8)), nil)
        }
        guard request.method == "POST" else { return (Self.plain(405, "Use POST.", headers: [("Allow", "POST")]), nil) }

        // 3. The call.
        guard let json = try? JSONSerialization.jsonObject(with: request.body, options: [.fragmentsAllowed]) else {
            return (Self.json(["result": "invalid JSON request"]), nil)
        }
        if let batch = json as? [[String: Any]] {
            var replies: [[String: Any]] = []
            for item in batch.prefix(50) { replies.append(await call(item, now: context.now).reply) }
            return (Self.json(replies), (RemoteAuditEvent.Name.commandPrefix + "transmission", "batch of \(batch.count)", true))
        }
        guard let object = json as? [String: Any] else { return (Self.json(["result": "invalid JSON request"]), nil) }
        let outcome = await call(object, now: context.now)
        let audit = outcome.changesState ? (RemoteAuditEvent.Name.commandPrefix + "transmission", outcome.method, outcome.ok) : nil
        return (Self.json(outcome.reply), audit)
    }

    /// The browser remote's controls use the same calls, after its own sign-in and CSRF checks.
    /// Returns the classic-form JSON reply and, for state-changing calls, the method name.
    func callFromBrowser(body: Data, now: Date) async -> (reply: Data, changedState: String?, ok: Bool) {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return (Data(#"{"result":"invalid JSON request"}"#.utf8), nil, false)
        }
        let outcome = await call(object, now: now)
        let data = (try? JSONSerialization.data(withJSONObject: outcome.reply, options: [.sortedKeys])) ?? Data("{}".utf8)
        return (data, outcome.changesState ? outcome.method : nil, outcome.ok)
    }

    private func isAuthorized(_ header: String, now: Date) async -> Bool {
        let key = Data(SHA256.hash(data: Data(cacheSalt) + Data(header.utf8)))
        let generation = await credentials.passwordGeneration
        if let cached = verified[key], cached.generation == generation, cached.expires > now { return true }
        guard let (user, password) = Self.basicCredentials(header), ConstantTime.equals(Array(user.utf8), Array(username.utf8)),
              await credentials.verifyPassword(password) else { return false }
        verified = verified.filter { $0.value.expires > now }
        if verified.count > 32 { verified.removeAll() }
        verified[key] = (generation, now.addingTimeInterval(Self.credentialCacheLifetime))
        return true
    }

    static func basicCredentials(_ header: String) -> (String, String)? {
        let parts = header.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "basic",
              let data = Data(base64Encoded: String(parts[1]).trimmingCharacters(in: .whitespaces)),
              let text = String(data: data, encoding: .utf8), let colon = text.firstIndex(of: ":") else { return nil }
        return (String(text[..<colon]), String(text[text.index(after: colon)...]))
    }

    // MARK: Dispatch

    private struct Outcome {
        var reply: [String: Any]
        var method: String
        var ok: Bool
        var changesState: Bool
    }

    private func call(_ object: [String: Any], now: Date) async -> Outcome {
        let isJSONRPC = (object["jsonrpc"] as? String) == "2.0"
        let rawMethod = object["method"] as? String ?? ""
        let method = isJSONRPC ? rawMethod.replacingOccurrences(of: "_", with: "-") : rawMethod
        var args = (isJSONRPC ? object["params"] : object["arguments"]) as? [String: Any] ?? [:]
        if isJSONRPC { args = TransmissionKeys.toLegacy(args) }
        let changes = !Self.readOnlyMethods.contains(method)

        let result: Result<[String: Any], RPCFailure>
        do {
            result = .success(try await perform(method, args, now: now))
        } catch let failure as RPCFailure {
            result = .failure(failure)
        } catch {
            result = .failure(RPCFailure(message: error.localizedDescription))
        }

        if isJSONRPC {
            var reply: [String: Any] = ["jsonrpc": "2.0", "id": object["id"] ?? NSNull()]
            switch result {
            case .success(let r): reply["result"] = TransmissionKeys.toSnake(r)
            case .failure(let f): reply["error"] = ["code": f.code, "message": f.message]
            }
            return Outcome(reply: reply, method: method, ok: (try? result.get()) != nil, changesState: changes)
        }
        var reply: [String: Any] = [:]
        if let tag = object["tag"] { reply["tag"] = tag }
        switch result {
        case .success(let r): reply["result"] = "success"; reply["arguments"] = r
        case .failure(let f): reply["result"] = f.message; reply["arguments"] = [String: Any]()
        }
        return Outcome(reply: reply, method: method, ok: (try? result.get()) != nil, changesState: changes)
    }

    struct RPCFailure: Error {
        var message: String
        var code = 1
        static func unknownMethod(_ m: String) -> RPCFailure { RPCFailure(message: "method name not recognized: \(m)", code: -32601) }
        static let unsupported = RPCFailure(message: "Torrentia doesn’t support this on this Mac.")
    }

    static let readOnlyMethods: Set<String> = ["session-get", "session-stats", "torrent-get", "free-space", "port-test", "group-get"]

    private func perform(_ method: String, _ args: [String: Any], now: Date) async throws -> [String: Any] {
        switch method {
        case "session-get": return await sessionGet(fields: args["fields"] as? [String])
        case "session-set": try await sessionSet(args); return [:]
        case "session-stats": return await sessionStats()
        case "session-close": throw RPCFailure(message: "Torrentia can’t be quit remotely.")
        case "torrent-get": return await torrentGet(args, now: now)
        case "torrent-set": try await torrentSet(args); return [:]
        case "torrent-add": return try await torrentAdd(args)
        case "torrent-remove":
            let ids = await resolve(args["ids"], now: now)
            let delete = (args["delete-local-data"] as? Bool) ?? false
            try await dataSource.remotePerform(.remove(ids, deleteData: delete))
            for id in ids { if let n = numericIDs[id] { removed.append((n, now)) } }
            return [:]
        case "torrent-start": try await dataSource.remotePerform(.start(await resolve(args["ids"], now: now))); return [:]
        case "torrent-stop": try await dataSource.remotePerform(.pause(await resolve(args["ids"], now: now))); return [:]
        case "torrent-start-now": try await action(args, .startNow, now: now); return [:]
        case "torrent-verify": try await action(args, .verify, now: now); return [:]
        case "torrent-reannounce": try await action(args, .reannounce, now: now); return [:]
        case "torrent-set-location":
            guard let location = args["location"] as? String, !location.isEmpty else { throw RPCFailure(message: "location is required") }
            try await action(args, .move(to: location, moveData: (args["move"] as? Bool) ?? false), now: now)
            return [:]
        case "torrent-rename-path":
            let ids = await resolve(args["ids"], now: now)
            guard ids.count == 1, let path = args["path"] as? String, let name = args["name"] as? String else {
                throw RPCFailure(message: "torrent-rename-path needs exactly one torrent, a path and a name")
            }
            guard let extended else { throw RPCFailure.unsupported }
            try await extended.remoteAction(ids, .rename(from: path, to: name))
            return ["path": path, "name": name, "id": numericID(ids[0])]
        case "queue-move-top": try await action(args, .queue(.top), now: now); return [:]
        case "queue-move-up": try await action(args, .queue(.up), now: now); return [:]
        case "queue-move-down": try await action(args, .queue(.down), now: now); return [:]
        case "queue-move-bottom": try await action(args, .queue(.bottom), now: now); return [:]
        case "free-space":
            guard let extended, let path = args["path"] as? String else { throw RPCFailure(message: "path is required") }
            guard let space = await extended.remoteFreeSpace(path) else { throw RPCFailure(message: "Torrentia can’t see that folder.") }
            return ["path": path, "size-bytes": space.free, "total_size": space.total]
        case "port-test":
            guard let extended else { throw RPCFailure.unsupported }
            let ipv6 = (args["ip_protocol"] as? String)?.lowercased() == "ipv6"
            guard let open = await extended.remotePortTest(ipv6: ipv6) else { throw RPCFailure(message: "The port check couldn’t be completed.") }
            return ["port-is-open": open, "ip_protocol": ipv6 ? "ipv6" : "ipv4"]
        case "blocklist-update":
            guard let extended else { throw RPCFailure.unsupported }
            return ["blocklist-size": try await extended.remoteUpdateBlocklist()]
        case "group-get":
            guard let extended else { return ["group": [Any]()] }
            let wanted = (args["group"] as? [String]) ?? (args["group"] as? String).map { [$0] }
            let groups = await extended.remoteGroups().filter { wanted == nil || wanted!.contains($0.name) }
            return ["group": groups.map(Self.groupDictionary)]
        case "group-set":
            guard let extended, let name = args["name"] as? String else { throw RPCFailure(message: "name is required") }
            let current = await extended.remoteGroups().first { $0.name == name } ?? RemoteBandwidthGroup(name: name, downloadLimit: 0, uploadLimit: 0)
            var group = current
            if let on = args["speed-limit-down-enabled"] as? Bool, !on { group.downloadLimit = 0 }
            if let v = Self.int(args["speed-limit-down"]), (args["speed-limit-down-enabled"] as? Bool) ?? true { group.downloadLimit = v * Self.speedBytes }
            if let on = args["speed-limit-up-enabled"] as? Bool, !on { group.uploadLimit = 0 }
            if let v = Self.int(args["speed-limit-up"]), (args["speed-limit-up-enabled"] as? Bool) ?? true { group.uploadLimit = v * Self.speedBytes }
            try await extended.remoteSetGroup(group)
            return [:]
        default:
            throw RPCFailure.unknownMethod(method)
        }
    }

    private func action(_ args: [String: Any], _ action: RemoteTorrentAction, now: Date) async throws {
        guard let extended else { throw RPCFailure.unsupported }
        try await extended.remoteAction(await resolve(args["ids"], now: now), action)
    }

    // MARK: IDs

    private func numericID(_ id: TorrentID) -> Int {
        if let n = numericIDs[id] { return n }
        let n = nextID
        nextID += 1
        numericIDs[id] = n
        torrentIDs[n] = id
        return n
    }

    /// Transmission's "ids": a number, a hash, a list of either, "recently-active", or
    /// absent for every torrent.
    private func resolve(_ value: Any?, now: Date) async -> [TorrentID] {
        let all = await dataSource.remoteTorrents()
        for t in all { _ = numericID(t.id) }
        guard let value else { return all.map(\.id) }
        if let text = value as? String, text == "recently-active" {
            return all.filter { $0.downloadRate > 0 || $0.uploadRate > 0 || $0.activity.isChecking || $0.activity == .movingStorage
                || now.timeIntervalSince($0.addedDate) < 60 }.map(\.id)
        }
        let items: [Any] = (value as? [Any]) ?? [value]
        var result: [TorrentID] = []
        var byHash: [String: TorrentID]?
        for item in items.prefix(RemoteRequestHandler.maximumIDs) {
            if let n = Self.int(item), let id = torrentIDs[n] { result.append(id); continue }
            if let s = item as? String {
                // Built once per request, so a long list of hashes doesn't rescan the library.
                if byHash == nil {
                    var table: [String: TorrentID] = [:]
                    for t in all {
                        for hash in [t.infoHashes.v1, t.infoHashes.v2, t.id.rawValue] { if let hash { table[hash.lowercased()] = t.id } }
                    }
                    byHash = table
                }
                if let match = byHash?[s.lowercased()] { result.append(match) }
            }
        }
        return result
    }

    // MARK: torrent-get

    private func torrentGet(_ args: [String: Any], now: Date) async -> [String: Any] {
        let fields = (args["fields"] as? [String]) ?? ["id", "name", "status", "percentDone", "rateDownload", "rateUpload"]
        let recentlyActive = (args["ids"] as? String) == "recently-active"
        let ids = await resolve(args["ids"], now: now)
        let needs = TransmissionFields.needs(for: fields)
        var states: [RemoteTorrentState]
        if let extended {
            states = await extended.remoteStates(args["ids"] == nil ? nil : ids, needs: needs)
        } else {
            let wanted = Set(ids)
            states = await dataSource.remoteTorrents().filter { wanted.contains($0.id) }.map { RemoteTorrentState(snapshot: $0) }
        }
        states.sort { numericID($0.snapshot.id) < numericID($1.snapshot.id) }
        let rows = states.map { TransmissionFields.dictionary(for: $0, id: numericID($0.snapshot.id), fields: fields, now: now) }
        var result: [String: Any]
        if (args["format"] as? String) == "table" {
            result = ["torrents": [fields] + rows.map { row in fields.map { row[$0] ?? NSNull() } }]
        } else {
            result = ["torrents": rows]
        }
        if recentlyActive {
            removed.removeAll { now.timeIntervalSince($0.date) > 120 }
            result["removed"] = removed.map(\.id)
        }
        return result
    }

    // MARK: torrent-set

    private func torrentSet(_ args: [String: Any]) async throws {
        guard let extended else { throw RPCFailure.unsupported }
        let ids = await resolve(args["ids"], now: Date())
        guard !ids.isEmpty else { return }
        var c = RemoteTorrentChanges()
        if let limited = args["downloadLimited"] as? Bool, !limited { c.downloadLimit = 0 }
        if let v = Self.int(args["downloadLimit"]), (args["downloadLimited"] as? Bool) ?? true { c.downloadLimit = v * Self.speedBytes }
        if let limited = args["uploadLimited"] as? Bool, !limited { c.uploadLimit = 0 }
        if let v = Self.int(args["uploadLimit"]), (args["uploadLimited"] as? Bool) ?? true { c.uploadLimit = v * Self.speedBytes }
        if let v = Self.int(args["bandwidthPriority"]) { c.priority = v > 0 ? .high : (v < 0 ? .low : .normal) }
        if let honors = args["honorsSessionLimits"] as? Bool { c.ignoresGlobalLimits = !honors }
        if let labels = args["labels"] as? [String] { c.labels = labels }
        if let seq = (args["sequential_download"] ?? args["sequentialDownload"]) as? Bool { c.sequential = seq }
        if let v = Self.int(args["peer-limit"]) { c.peerLimit = max(0, v) }
        if let group = args["group"] as? String { c.groupName = .some(group.isEmpty ? nil : group) }

        // Seeding: modes are 0 = global, 1 = this torrent's limit, 2 = unlimited.
        let ratioMode = Self.int(args["seedRatioMode"]), idleMode = Self.int(args["seedIdleMode"])
        if ratioMode != nil || idleMode != nil || args["seedRatioLimit"] != nil || args["seedIdleLimit"] != nil {
            let current = await extended.remoteStates([ids[0]], needs: []).first?.seedingLimits
            var limits = current ?? SeedingLimits()
            if let r = Self.double(args["seedRatioLimit"]) { limits.ratio = r }
            if let i = Self.int(args["seedIdleLimit"]) { limits.idleMinutes = i }
            if ratioMode == 2 { limits.ratio = nil }
            if idleMode == 2 { limits.idleMinutes = nil }
            c.seedingLimits = (ratioMode == 0 && idleMode == 0) ? .some(nil) : .some(limits)
        }

        var priorities: [Int: FilePriority] = [:]
        for i in Self.fileIndices(args["files-unwanted"]) { priorities[i] = .skip }
        for (key, p) in [("priority-low", FilePriority.low), ("priority-normal", .normal), ("priority-high", .high)] {
            for i in Self.fileIndices(args[key]) where priorities[i] != .skip { priorities[i] = p }
        }
        for i in Self.fileIndices(args["files-wanted"]) where priorities[i] == nil || priorities[i] == .skip { priorities[i] = .normal }
        if !priorities.isEmpty { c.filePriorities = priorities }

        if args["trackerList"] != nil || args["trackerAdd"] != nil || args["trackerRemove"] != nil || args["trackerReplace"] != nil {
            c.trackers = try await trackerChanges(args, id: ids[0], extended: extended)
        }
        if let location = args["location"] as? String, !location.isEmpty {
            try await extended.remoteAction(ids, .move(to: location, moveData: true))
        }
        if let position = Self.int(args["queuePosition"]) {
            try await extended.remoteAction(ids, .queue(position <= 0 ? .top : .bottom))
        }
        if !c.isEmpty { try await extended.remoteChange(ids, c) }
    }

    private func trackerChanges(_ args: [String: Any], id: TorrentID, extended: RemoteControlExtendedDataSource) async throws -> [TrackerEntry] {
        if let list = args["trackerList"] as? String {
            return TransmissionFields.parseTrackerList(list)
        }
        let current = await extended.remoteStates([id], needs: .trackers).first?.trackers ?? []
        var entries = current.map { TrackerEntry(url: $0.url, tier: $0.tier) }
        // Tracker ids are their position in the list.
        let removeIDs = Set(Self.ints(args["trackerRemove"]))
        var replaced = entries
        if let pairs = args["trackerReplace"] as? [Any] {
            var i = 0
            while i + 1 < pairs.count {
                if let index = Self.int(pairs[i]), replaced.indices.contains(index), let url = pairs[i + 1] as? String { replaced[index].url = url }
                i += 2
            }
        }
        entries = replaced.enumerated().filter { !removeIDs.contains($0.offset) }.map(\.element)
        let nextTier = (entries.map(\.tier).max() ?? -1) + 1
        for (n, url) in ((args["trackerAdd"] as? [String]) ?? []).enumerated() where !entries.contains(where: { $0.url == url }) {
            entries.append(TrackerEntry(url: url, tier: nextTier + n))
        }
        return entries
    }

    // MARK: torrent-add

    private func torrentAdd(_ args: [String: Any]) async throws -> [String: Any] {
        guard let extended else { throw RPCFailure.unsupported }
        let source: RemoteAddRequest.Source
        if let meta = args["metainfo"] as? String {
            guard let data = Data(base64Encoded: meta, options: .ignoreUnknownCharacters), !data.isEmpty,
                  data.count <= RemoteRequestHandler.maximumTorrentFileBytes else { throw RPCFailure(message: "invalid or corrupt torrent file") }
            source = .torrentFile(data)
        } else if let filename = (args["filename"] as? String)?.trimmingCharacters(in: .whitespaces), !filename.isEmpty {
            if filename.lowercased().hasPrefix("magnet:") {
                source = .magnet(filename)
            } else if let url = URL(string: filename), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                source = .url(url)
            } else {
                throw RPCFailure(message: "Torrentia can only add magnet links, web addresses or uploaded torrent files.")
            }
        } else {
            throw RPCFailure(message: "no filename or metainfo specified")
        }
        var request = RemoteAddRequest(source: source)
        request.downloadFolder = (args["download-dir"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        request.paused = args["paused"] as? Bool
        request.labels = (args["labels"] as? [String]) ?? []
        request.sequential = ((args["sequential_download"] ?? args["sequentialDownload"]) as? Bool) ?? false
        for i in Self.fileIndices(args["files-unwanted"]) { request.filePriorities[i] = .skip }
        for (key, p) in [("priority-low", FilePriority.low), ("priority-high", .high)] {
            for i in Self.fileIndices(args[key]) where request.filePriorities[i] != .skip { request.filePriorities[i] = p }
        }
        let added = try await extended.remoteAdd(request)
        let info: [String: Any] = ["id": numericID(added.id), "name": added.name, "hashString": added.id.rawValue]
        return [added.isDuplicate ? "torrent-duplicate" : "torrent-added": info]
    }

    // MARK: session

    private func sessionGet(fields: [String]?) async -> [String: Any] {
        let version = extended?.appVersion ?? "2"
        var d: [String: Any] = [
            "rpc-version": Self.rpcVersion, "rpc-version-minimum": 14, "rpc-version-semver": Self.rpcVersionSemver,
            "version": "4.0.6 (Torrentia \(version))", "session-id": sessionID, "config-dir": "",
            "units": ["speed-units": ["kB/s", "MB/s", "GB/s", "TB/s"], "speed-bytes": Self.speedBytes,
                      "size-units": ["kB", "MB", "GB", "TB"], "size-bytes": 1000,
                      "memory-units": ["KiB", "MiB", "GiB", "TiB"], "memory-bytes": 1024],
            "download-queue-enabled": true, "seed-queue-enabled": true, "cache-size-mb": 0,
            "script-torrent-done-enabled": false, "script-torrent-done-filename": "",
        ]
        if let extended {
            let s = await extended.remoteSettings()
            func kb(_ v: Int?) -> Int { (v ?? 0) / Self.speedBytes }
            d["download-dir"] = s.downloadFolder ?? ""
            d["incomplete-dir"] = s.incompleteFolder ?? ""
            d["incomplete-dir-enabled"] = s.incompleteFolderEnabled ?? false
            d["rename-partial-files"] = s.partSuffix ?? false
            d["start-added-torrents"] = s.startAddedTorrents ?? true
            d["trash-original-torrent-files"] = s.trashTorrentFiles ?? false
            d["speed-limit-down"] = kb(s.downloadLimit); d["speed-limit-down-enabled"] = (s.downloadLimit ?? 0) > 0
            d["speed-limit-up"] = kb(s.uploadLimit); d["speed-limit-up-enabled"] = (s.uploadLimit ?? 0) > 0
            d["alt-speed-down"] = kb(s.alternativeDownloadLimit); d["alt-speed-up"] = kb(s.alternativeUploadLimit)
            d["alt-speed-enabled"] = s.alternativeSpeedsEnabled ?? false
            d["alt-speed-time-enabled"] = s.scheduleEnabled ?? false
            d["download-queue-size"] = s.maxActiveDownloads ?? 3
            d["seed-queue-size"] = s.maxActiveSeeds ?? 5
            let ratio = s.seedRatioLimit ?? nil
            d["seedRatioLimit"] = ratio ?? 2.0; d["seedRatioLimited"] = ratio != nil
            let idle = s.idleSeedingMinutes ?? nil
            d["idle-seeding-limit"] = idle ?? 30; d["idle-seeding-limit-enabled"] = idle != nil
            d["peer-limit-global"] = s.maxConnections ?? 300; d["peer-limit-per-torrent"] = s.maxConnectionsPerTorrent ?? 60
            d["peer-port"] = s.listenPort ?? 0; d["peer-port-random-on-start"] = s.randomPortOnLaunch ?? false
            d["port-forwarding-enabled"] = s.portForwarding ?? false
            d["dht-enabled"] = s.dht ?? true; d["pex-enabled"] = s.pex ?? true; d["lpd-enabled"] = s.lsd ?? false
            d["utp-enabled"] = s.utp ?? true
            d["encryption"] = { switch s.encryption ?? .preferred { case .required: "required"; case .preferred: "preferred"; case .disabled: "tolerated" } }()
            d["blocklist-enabled"] = s.blocklistEnabled ?? false; d["blocklist-url"] = s.blocklistURL ?? ""
            d["blocklist-size"] = s.blocklistRuleCount ?? 0
            d["queue-stalled-enabled"] = s.stalledEnabled ?? true; d["queue-stalled-minutes"] = s.stalledMinutes ?? 30
            if let folder = s.downloadFolder, let space = await extended.remoteFreeSpace(folder) { d["download-dir-free-space"] = space.free }
        }
        guard let fields, !fields.isEmpty else { return d }
        return d.filter { fields.contains($0.key) }
    }

    private func sessionSet(_ a: [String: Any]) async throws {
        guard let extended else { throw RPCFailure.unsupported }
        var s = RemoteSessionSettings()
        func kb(_ key: String) -> Int? { Self.int(a[key]).map { max(0, $0) * Self.speedBytes } }
        s.downloadFolder = a["download-dir"] as? String
        s.incompleteFolder = a["incomplete-dir"] as? String
        s.incompleteFolderEnabled = a["incomplete-dir-enabled"] as? Bool
        s.partSuffix = a["rename-partial-files"] as? Bool
        s.startAddedTorrents = a["start-added-torrents"] as? Bool
        s.trashTorrentFiles = a["trash-original-torrent-files"] as? Bool
        let current = await extended.remoteSettings()
        if let on = a["speed-limit-down-enabled"] as? Bool {
            s.downloadLimit = on ? (kb("speed-limit-down") ?? max(current.downloadLimit ?? 0, Self.speedBytes * 100)) : 0
        } else if let v = kb("speed-limit-down"), (current.downloadLimit ?? 0) > 0 { s.downloadLimit = v }
        if let on = a["speed-limit-up-enabled"] as? Bool {
            s.uploadLimit = on ? (kb("speed-limit-up") ?? max(current.uploadLimit ?? 0, Self.speedBytes * 100)) : 0
        } else if let v = kb("speed-limit-up"), (current.uploadLimit ?? 0) > 0 { s.uploadLimit = v }
        s.alternativeDownloadLimit = kb("alt-speed-down")
        s.alternativeUploadLimit = kb("alt-speed-up")
        s.alternativeSpeedsEnabled = a["alt-speed-enabled"] as? Bool
        s.scheduleEnabled = a["alt-speed-time-enabled"] as? Bool
        s.maxActiveDownloads = Self.int(a["download-queue-size"]).map { max(1, $0) }
        s.maxActiveSeeds = Self.int(a["seed-queue-size"]).map { max(0, $0) }
        if let limited = a["seedRatioLimited"] as? Bool {
            s.seedRatioLimit = .some(limited ? (Self.double(a["seedRatioLimit"]) ?? current.seedRatioLimit ?? 2.0) : nil)
        } else if let r = Self.double(a["seedRatioLimit"]), (current.seedRatioLimit ?? nil) != nil { s.seedRatioLimit = .some(r) }
        if let limited = a["idle-seeding-limit-enabled"] as? Bool {
            s.idleSeedingMinutes = .some(limited ? (Self.int(a["idle-seeding-limit"]) ?? current.idleSeedingMinutes ?? 30) : nil)
        } else if let i = Self.int(a["idle-seeding-limit"]), (current.idleSeedingMinutes ?? nil) != nil { s.idleSeedingMinutes = .some(i) }
        s.maxConnections = Self.int(a["peer-limit-global"])
        s.maxConnectionsPerTorrent = Self.int(a["peer-limit-per-torrent"])
        s.listenPort = Self.int(a["peer-port"])
        s.randomPortOnLaunch = a["peer-port-random-on-start"] as? Bool
        s.portForwarding = a["port-forwarding-enabled"] as? Bool
        s.dht = a["dht-enabled"] as? Bool; s.pex = a["pex-enabled"] as? Bool; s.lsd = a["lpd-enabled"] as? Bool
        s.utp = a["utp-enabled"] as? Bool
        switch a["encryption"] as? String {
        case "required"?: s.encryption = .required
        case "preferred"?: s.encryption = .preferred
        case "tolerated"?: s.encryption = .disabled
        default: break
        }
        s.blocklistEnabled = a["blocklist-enabled"] as? Bool
        s.blocklistURL = a["blocklist-url"] as? String
        s.stalledEnabled = a["queue-stalled-enabled"] as? Bool
        s.stalledMinutes = Self.int(a["queue-stalled-minutes"])
        try await extended.remoteApplySettings(s)
    }

    private func sessionStats() async -> [String: Any] {
        let torrents = await dataSource.remoteTorrents()
        let session = await dataSource.remoteSession()
        let active = torrents.filter { $0.downloadRate > 0 || $0.uploadRate > 0 }.count
        let paused = torrents.filter { $0.isPaused }.count
        let all = await extended?.remoteStatistics() ?? RemoteStatistics()
        return [
            "activeTorrentCount": active, "pausedTorrentCount": paused, "torrentCount": torrents.count,
            "downloadSpeed": session.payloadDownloadRate, "uploadSpeed": session.payloadUploadRate,
            "cumulative-stats": ["uploadedBytes": all.uploaded, "downloadedBytes": all.downloaded, "filesAdded": all.torrentsAdded,
                                 "sessionCount": all.sessions, "secondsActive": all.secondsActive],
            "current-stats": ["uploadedBytes": session.sessionUploaded, "downloadedBytes": session.sessionDownloaded,
                              "filesAdded": 0, "sessionCount": 1, "secondsActive": 0],
        ]
    }

    private static func groupDictionary(_ g: RemoteBandwidthGroup) -> [String: Any] {
        ["name": g.name, "honorsSessionLimits": true,
         "speed-limit-down-enabled": g.downloadLimit > 0, "speed-limit-down": g.downloadLimit / speedBytes,
         "speed-limit-up-enabled": g.uploadLimit > 0, "speed-limit-up": g.uploadLimit / speedBytes]
    }

    // MARK: Helpers

    /// Far above any real limit, index or id, and small enough that turning kB into bytes or
    /// minutes into seconds can't overflow.
    static let largestInt = 1 << 40

    static func int(_ v: Any?) -> Int? {
        let value: Int?
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { value = n.intValue }
        else if let s = v as? String { value = Int(s) }
        else { value = nil }
        return value.map { min(max($0, -largestInt), largestInt) }
    }

    /// Never infinite or NaN: those can't be written to the settings file.
    static func double(_ v: Any?) -> Double? {
        let value: Double?
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { value = n.doubleValue }
        else if let s = v as? String { value = Double(s) }
        else { value = nil }
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    static func ints(_ v: Any?) -> [Int] { ((v as? [Any]) ?? []).compactMap { int($0) } }

    /// Positions in a torrent's file list; negative ones name nothing.
    static func fileIndices(_ v: Any?) -> [Int] { ints(v).filter { $0 >= 0 } }

    static func json(_ object: Any) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])) ?? Data("{}".utf8)
        return HTTPResponse(status: 200, headers: [("Content-Type", "application/json; charset=utf-8")], body: data)
    }

    static func plain(_ status: Int, _ message: String, headers: [(String, String)] = []) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")] + headers, body: Data(message.utf8))
    }

    static func unauthorized() -> HTTPResponse {
        plain(401, "Unauthorized: sign in with the Torrentia Remote Access user name and password.",
              headers: [("WWW-Authenticate", "Basic realm=\"Torrentia\"")])
    }
}
