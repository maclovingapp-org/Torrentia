import Foundation
import TorrentiaDomain

/// Per-request facts supplied by the transport (or by a test).
struct RemoteRequestContext: Sendable {
    var remoteAddress: IPAddress
    var now: Date

    init(remoteAddress: IPAddress, now: Date = Date()) {
        self.remoteAddress = remoteAddress
        self.now = now
    }
}

/// The whole HTTP pipeline as a function from request to response. It owns no sockets, so
/// every security rule can be exercised directly in tests; `RemoteAccessServer` only adds
/// framing and transport.
///
/// Checks run in a fixed order, cheapest and least trusting first:
/// source address → Host → preflight → path shape → credentials in URL → static asset or
/// API (custom header → fetch metadata → Origin → throttle / session → CSRF → route).
actor RemoteRequestHandler {
    static let sessionCookie = "torrentia_session"
    static let apiHeader = "x-torrentia-request"
    static let csrfHeader = "x-csrf-token"
    static let maximumIDs = 1000
    static let maximumAddLength = 8 * 1024
    static let maximumTorrentFileBytes = 4 * 1024 * 1024

    nonisolated let addressPolicy: RemoteAddressPolicy
    private(set) var hostPolicy: HostPolicy
    private let credentials: RemoteCredentialManager
    private let dataSource: RemoteControlDataSource
    private let auditSink: RemoteAuditSink
    private let usesTLS: Bool
    private var throttle = LoginThrottle()
    /// Transmission's protocol, when turned on.
    private let transmission: TransmissionRPC?
    /// The same calls, always available to the signed-in browser remote.
    private let controls: TransmissionRPC
    /// The plain-HTTP listener for Transmission apps answers nothing else.
    private let transmissionOnly: Bool

    init(configuration: RemoteAccessConfiguration, hostPolicy: HostPolicy, credentials: RemoteCredentialManager,
         dataSource: RemoteControlDataSource, audit: RemoteAuditSink, transmissionOnly: Bool = false,
         transmission: TransmissionRPC? = nil) {
        addressPolicy = RemoteAddressPolicy(allowLAN: configuration.allowLAN,
                                            allowedNetworks: configuration.allowedNetworks)
        self.hostPolicy = hostPolicy
        usesTLS = hostPolicy.usesTLS
        self.credentials = credentials
        self.dataSource = dataSource
        auditSink = audit
        self.transmissionOnly = transmissionOnly
        let rpc = transmission ?? (configuration.transmissionRPCEnabled
            ? TransmissionRPC(credentials: credentials, dataSource: dataSource, username: configuration.transmissionUsername) : nil)
        self.transmission = rpc
        controls = rpc ?? TransmissionRPC(credentials: credentials, dataSource: dataSource, username: configuration.transmissionUsername)
    }

    func updateHostPolicy(_ policy: HostPolicy) {
        hostPolicy = HostPolicy(port: policy.port, usesTLS: usesTLS, names: policy.names)
    }

    /// Test hook: lets throttle tests use short windows.
    func setThrottle(_ throttle: LoginThrottle) {
        self.throttle = throttle
    }

    // MARK: Entry points

    /// Called by the transport before reading anything from a new connection.
    func admitConnection(from address: IPAddress, now: Date = Date()) async -> Bool {
        if addressPolicy.allows(address) { return true }
        await audit(RemoteAuditEvent.Name.rejectedIP, address: address, now: now, detail: "Address outside allowed networks")
        return false
    }

    /// Called by the transport when the parser rejects a request.
    func malformed(status: Int, message: String, context: RemoteRequestContext) async -> HTTPResponse {
        await audit(RemoteAuditEvent.Name.rejectedMalformed, context, detail: "HTTP \(status): \(message)")
        return Self.error(status, message)
    }

    func handle(_ request: HTTPRequest, context: RemoteRequestContext) async -> HTTPResponse {
        guard addressPolicy.allows(context.remoteAddress) else {
            await audit(RemoteAuditEvent.Name.rejectedIP, context, detail: "Address outside allowed networks")
            return HTTPResponse(status: 403, dropConnection: true)
        }

        let hostHeader = request.header("host")
        guard let hostHeader, hostPolicy.allows(hostHeader) else {
            let shown = hostHeader.map { HostPolicy.split($0) != nil ? Self.printable($0) : "(malformed)" } ?? "(missing)"
            await audit(RemoteAuditEvent.Name.rejectedHost, context, detail: "Host \(shown)")
            return Self.error(421, "This server doesn’t answer to that host name.")
        }

        if request.method == "OPTIONS" {
            await audit(RemoteAuditEvent.Name.rejectedOrigin, context, detail: "CORS preflight refused")
            return Self.error(403, "Cross-origin requests are not allowed.")
        }

        // Any Origin that is present must be ours, even on reads.
        if let origin = request.header("origin"), !originMatches(origin, host: hostHeader) {
            await audit(RemoteAuditEvent.Name.rejectedOrigin, context, detail: "Origin \(Self.printable(origin))")
            return Self.error(403, "Cross-origin requests are not allowed.")
        }

        let path = request.rawPath
        guard Self.isSafePath(path) else {
            await audit(RemoteAuditEvent.Name.rejectedMalformed, context, detail: "Unsafe path refused")
            return Self.error(404, "Not found.")
        }

        if let key = request.queryItems.map(\.name).first(where: Self.isCredentialKey) {
            await audit(RemoteAuditEvent.Name.rejectedCredentialsInURL, context,
                        detail: "Query parameter “\(Self.printable(key))”")
            return Self.error(400, "Credentials must never be sent in a URL.")
        }

        if path == TransmissionRPC.path || path == TransmissionRPC.path + "/" {
            guard let transmission else { return Self.error(404, "Not found.") }
            let (response, event) = await transmission.handle(request, context: context)
            if let event { await audit(event.event, context, detail: event.detail, succeeded: event.ok) }
            return response
        }
        if transmissionOnly { return Self.error(404, "Not found.") }
        if path == "/transmission/web" || path.hasPrefix("/transmission/web/") {
            return HTTPResponse(status: 301, headers: [("Location", "/")], body: Data())
        }
        if path == "/api" || path.hasPrefix("/api/") {
            return await handleAPI(request, path: path, host: hostHeader, context: context)
        }
        return serveAsset(request, path: path)
    }

    // MARK: Static assets

    private func serveAsset(_ request: HTTPRequest, path: String) -> HTTPResponse {
        guard let asset = WebAssets.asset(for: path) else { return Self.error(404, "Not found.") }
        guard request.method == "GET" else {
            return Self.error(405, "Method not allowed.", headers: [("Allow", "GET")])
        }
        return HTTPResponse(status: 200, headers: [("Content-Type", asset.contentType)], body: asset.body)
    }

    // MARK: API

    private func handleAPI(_ request: HTTPRequest, path: String, host: String,
                           context: RemoteRequestContext) async -> HTTPResponse {
        // A cross-site form, <img> or <script> cannot attach a custom header, and a
        // cross-site fetch that tries to would need a preflight, which is refused above.
        guard request.header(Self.apiHeader) == "1" else {
            await audit(RemoteAuditEvent.Name.rejectedHeader, context, detail: "Missing X-Torrentia-Request on \(path)")
            return Self.error(403, "Missing X-Torrentia-Request header.")
        }
        if let site = request.header("sec-fetch-site")?.lowercased(), site != "same-origin", site != "none" {
            await audit(RemoteAuditEvent.Name.rejectedOrigin, context, detail: "Sec-Fetch-Site \(Self.printable(site))")
            return Self.error(403, "Cross-origin requests are not allowed.")
        }

        let method = request.method
        let isStateChanging = ["POST", "PUT", "PATCH", "DELETE"].contains(method)
        if isStateChanging {
            let origin = request.header("origin") ?? request.header("referer").flatMap(Self.origin(ofURL:))
            guard let origin, originMatches(origin, host: host) else {
                await audit(RemoteAuditEvent.Name.rejectedOrigin, context,
                            detail: "\(method) \(path) without a matching Origin")
                return Self.error(403, "Missing or foreign Origin header.")
            }
            if !request.body.isEmpty {
                let type = request.header("content-type")?.lowercased() ?? ""
                guard type == "application/json" || type.hasPrefix("application/json;") else {
                    return Self.error(415, "Send JSON with Content-Type: application/json.")
                }
            }
        }

        switch (method, path) {
        case ("POST", "/api/login"):
            return await login(request, context: context)
        case ("POST", "/api/pair"):
            return await pair(request, context: context)
        default:
            break
        }

        guard let route = Route(method: method, path: path) else {
            return Self.error(404, "Not found.")
        }
        if case .methodNotAllowed(let allowed) = route {
            return Self.error(405, "Method not allowed.", headers: [("Allow", allowed)])
        }

        guard let token = request.cookie(Self.sessionCookie),
              let session = await credentials.validateSession(token: token, now: context.now) else {
            await audit(RemoteAuditEvent.Name.rejectedAuth, context, detail: "\(method) \(path) without a valid session")
            return Self.error(401, "Sign in to continue.")
        }

        if isStateChanging {
            guard let supplied = request.header(Self.csrfHeader), ConstantTime.equals(supplied, session.csrfToken) else {
                await audit(RemoteAuditEvent.Name.rejectedCSRF, context, detail: "\(method) \(path)")
                return Self.error(403, "Missing or invalid CSRF token.")
            }
        }

        switch route {
        case .session:
            return Self.json(200, SessionInfo(csrfToken: session.csrfToken, expires: session.expires))
        case .logout:
            await credentials.revokeSession(id: session.id)
            await audit(RemoteAuditEvent.Name.logout, context, detail: "Session ended", succeeded: true)
            return Self.json(200, ["ok": true], headers: [("Set-Cookie", clearedCookie())])
        case .torrents:
            return await listTorrents(request)
        case .torrent(let rawID):
            guard let id = TorrentID(rawID), let detail = await dataSource.remoteDetail(id) else {
                return Self.error(404, "No such torrent.")
            }
            return Self.json(200, detail)
        case .stats:
            async let session = dataSource.remoteSession()
            async let torrents = dataSource.remoteTorrents()
            return Self.json(200, RemoteStats(session: await session, torrents: await torrents))
        case .start, .pause, .remove, .add:
            return await command(route, request: request, context: context)
        case .rpc:
            let result = await controls.callFromBrowser(body: request.body, now: context.now)
            if let method = result.changedState {
                await audit(RemoteAuditEvent.Name.commandPrefix + method, context, detail: method, succeeded: result.ok)
            }
            return HTTPResponse(status: 200, headers: [("Content-Type", "application/json; charset=utf-8"), ("Cache-Control", "no-store")],
                                body: result.reply)
        case .methodNotAllowed:
            return Self.error(405, "Method not allowed.")
        }
    }

    enum Route: Equatable {
        case session, logout, torrents, torrent(String), stats, start, pause, remove, add, rpc
        case methodNotAllowed(String)

        init?(method: String, path: String) {
            let get: Route?
            let post: Route?
            switch path {
            case "/api/session": get = .session; post = nil
            case "/api/logout": get = nil; post = .logout
            case "/api/torrents": get = .torrents; post = nil
            case "/api/stats": get = .stats; post = nil
            case "/api/torrents/start": get = nil; post = .start
            case "/api/torrents/pause": get = nil; post = .pause
            case "/api/torrents/remove": get = nil; post = .remove
            case "/api/torrents/add": get = nil; post = .add
            case "/api/rpc": get = nil; post = .rpc
            case "/api/login", "/api/pair":
                // POST is dispatched before routing; anything reaching here used another method.
                self = .methodNotAllowed("POST")
                return
            default:
                let prefix = "/api/torrents/"
                guard path.hasPrefix(prefix) else { return nil }
                let id = String(path.dropFirst(prefix.count))
                guard !id.isEmpty, !id.contains("/") else { return nil }
                get = .torrent(id); post = nil
            }
            switch method {
            case "GET": self = get ?? .methodNotAllowed(post != nil ? "POST" : "GET")
            case "POST": self = post ?? .methodNotAllowed(get != nil ? "GET" : "POST")
            default: self = .methodNotAllowed(get != nil ? "GET" : "POST")
            }
        }
    }

    // MARK: Authentication

    private func login(_ request: HTTPRequest, context: RemoteRequestContext) async -> HTTPResponse {
        if let refusal = await throttled(context) { return refusal }
        guard let body = try? JSONDecoder().decode(LoginBody.self, from: request.body) else {
            return Self.error(400, "Expected {\"password\": \"…\"}.")
        }
        let address = context.remoteAddress.description
        // Counted before the slow verification so parallel guesses can't all slip past the check.
        throttle.recordFailure(address: address, now: context.now)
        guard await credentials.verifyPassword(body.password) else {
            await audit(RemoteAuditEvent.Name.loginFailure, context, detail: "Incorrect password")
            return Self.error(401, "Incorrect password.")
        }
        throttle.recordSuccess(address: address)
        return await startSession(request, context: context, event: RemoteAuditEvent.Name.loginSuccess)
    }

    private func pair(_ request: HTTPRequest, context: RemoteRequestContext) async -> HTTPResponse {
        if let refusal = await throttled(context) { return refusal }
        guard let body = try? JSONDecoder().decode(PairBody.self, from: request.body) else {
            return Self.error(400, "Expected {\"code\": \"…\"}.")
        }
        let address = context.remoteAddress.description
        throttle.recordFailure(address: address, now: context.now)
        guard await credentials.redeemPairingCode(body.code, now: context.now) else {
            await audit(RemoteAuditEvent.Name.pairingFailure, context, detail: "Invalid or expired pairing code")
            return Self.error(401, "That pairing code is invalid or has expired.")
        }
        throttle.recordSuccess(address: address)
        return await startSession(request, context: context, event: RemoteAuditEvent.Name.pairingRedeemed)
    }

    private func throttled(_ context: RemoteRequestContext) async -> HTTPResponse? {
        guard case .throttled(let retryAfter) = throttle.check(address: context.remoteAddress.description,
                                                               now: context.now) else { return nil }
        await audit(RemoteAuditEvent.Name.throttled, context, detail: "Sign-in attempts paused for \(retryAfter)s")
        return Self.error(429, "Too many attempts. Try again later.", headers: [("Retry-After", String(retryAfter))])
    }

    private func startSession(_ request: HTTPRequest, context: RemoteRequestContext, event: String) async -> HTTPResponse {
        let session = await credentials.createSession(remoteAddress: context.remoteAddress.description,
                                                      userAgent: request.header("user-agent"), now: context.now)
        await audit(event, context, detail: "Session started", succeeded: true)
        let maxAge = max(0, Int(session.expires.timeIntervalSince(context.now)))
        var cookie = "\(Self.sessionCookie)=\(session.token); HttpOnly; SameSite=Strict; Path=/; Max-Age=\(maxAge)"
        if usesTLS { cookie += "; Secure" }
        return Self.json(200, SessionInfo(csrfToken: session.csrfToken, expires: session.expires),
                         headers: [("Set-Cookie", cookie)])
    }

    private func clearedCookie() -> String {
        "\(Self.sessionCookie)=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0" + (usesTLS ? "; Secure" : "")
    }

    // MARK: Reads

    private func listTorrents(_ request: HTTPRequest) async -> HTTPResponse {
        let search = request.queryItems.first { $0.name == "search" }?.value
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard search.count <= 200 else { return Self.error(400, "Search text is too long.") }
        var torrents = await dataSource.remoteTorrents()
        if !search.isEmpty {
            torrents = torrents.filter { $0.name.range(of: search, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        return Self.json(200, torrents.map(RemoteTorrentSummary.init))
    }

    // MARK: Commands

    private func command(_ route: Route, request: HTTPRequest, context: RemoteRequestContext) async -> HTTPResponse {
        let command: RemoteCommand
        let detail: String
        switch parseCommand(route, body: request.body) {
        case .success(let parsed):
            (command, detail) = parsed
        case .failure(let failure):
            return Self.error(failure.status, failure.message)
        }
        let event = RemoteAuditEvent.Name.commandPrefix + command.auditName
        do {
            try await dataSource.remotePerform(command)
            await audit(event, context, detail: detail, succeeded: true)
            return Self.json(200, ["ok": true])
        } catch {
            let reason = String(Redactor().redact(error.localizedDescription).prefix(200))
            await audit(event, context, detail: "\(detail) failed: \(reason)")
            return Self.error(500, reason.isEmpty ? "The command couldn’t be completed." : reason)
        }
    }

    struct CommandFailure: Error {
        var status: Int
        var message: String
    }

    private func parseCommand(_ route: Route, body: Data) -> Result<(RemoteCommand, String), CommandFailure> {
        func fail(_ message: String, _ status: Int = 400) -> Result<(RemoteCommand, String), CommandFailure> {
            .failure(CommandFailure(status: status, message: message))
        }
        switch route {
        case .start, .pause, .remove:
            guard let parsed = try? JSONDecoder().decode(IDsBody.self, from: body) else {
                return fail("Expected {\"ids\": […]}.")
            }
            guard !parsed.ids.isEmpty, parsed.ids.count <= Self.maximumIDs else {
                return fail("Provide between 1 and \(Self.maximumIDs) torrent ids.")
            }
            var ids: [TorrentID] = []
            for raw in parsed.ids {
                guard let id = TorrentID(raw) else { return fail("“\(Self.printable(raw))” is not a torrent id.") }
                if !ids.contains(id) { ids.append(id) }
            }
            let detail = "\(ids.count) torrent(s): " + ids.prefix(5).map(\.short).joined(separator: ", ")
            switch route {
            case .start: return .success((.start(ids), detail))
            case .pause: return .success((.pause(ids), detail))
            default:
                let deleteData = parsed.deleteData ?? false
                // Deleting files is irreversible, so it needs an explicit confirmation word
                // in addition to the flag; a stray boolean can't destroy data.
                if deleteData, parsed.confirm != "delete" {
                    return fail("Deleting data requires \"confirm\": \"delete\".", 422)
                }
                return .success((.remove(ids, deleteData: deleteData), detail + (deleteData ? " (with data)" : "")))
            }
        case .add:
            guard let parsed = try? JSONDecoder().decode(AddBody.self, from: body) else {
                return fail("Expected {\"magnet\"}, {\"url\"} or {\"torrentBase64\"}.")
            }
            let provided = [parsed.magnet, parsed.url, parsed.torrentBase64].compactMap { $0 }
            guard provided.count == 1 else { return fail("Provide exactly one of magnet, url or torrentBase64.") }
            if let magnet = parsed.magnet {
                guard magnet.utf8.count <= Self.maximumAddLength, let link = try? MagnetLink(parsing: magnet) else {
                    return fail("That isn’t a valid magnet link.")
                }
                return .success((.addMagnet(link.uri), "magnet \(link.id?.short ?? "?")"))
            }
            if let text = parsed.url {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.utf8.count <= 2048, let url = URL(string: trimmed),
                      url.scheme?.lowercased() == "https", let host = url.host(), !host.isEmpty,
                      url.user == nil, url.password == nil else {
                    return fail("Torrent URLs must be https:// links.")
                }
                return .success((.addTorrentURL(url), "url on \(host)"))
            }
            if let encoded = parsed.torrentBase64 {
                guard encoded.utf8.count <= (Self.maximumTorrentFileBytes / 3 + 1) * 4 + 4,
                      let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else {
                    return fail("The torrent file isn’t valid base64.")
                }
                guard data.count <= Self.maximumTorrentFileBytes else { return fail("The torrent file is too large.", 413) }
                guard data.first == UInt8(ascii: "d") else { return fail("That isn’t a torrent file.") }
                return .success((.addTorrentFile(data), "file of \(data.count) bytes"))
            }
            return fail("Nothing to add.")
        default:
            return fail("Unknown command.")
        }
    }

    // MARK: Origin

    private func originMatches(_ origin: String, host: String) -> Bool {
        guard let expected = hostPolicy.expectedOrigin(for: host) else { return false }
        return origin.lowercased() == expected.lowercased()
    }

    /// "https://host:port" from a Referer URL, or nil.
    static func origin(ofURL string: String) -> String? {
        guard let components = URLComponents(string: string), let scheme = components.scheme,
              let host = components.percentEncodedHost, !host.isEmpty else { return nil }
        let portPart = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(portPart)"
    }

    // MARK: Validation helpers

    /// Only plain ASCII paths are routable. Rejecting every "%" also rejects every encoded
    /// traversal trick ("%2e", "%2f", "%5c", "%00", double encoding) without decoding.
    static func isSafePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count <= 512 else { return false }
        guard !path.contains(".."), !path.contains("//") else { return false }
        return path.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "/"), UInt8(ascii: "-"),
                 UInt8(ascii: "_"), UInt8(ascii: "."):
                return true
            default:
                return false
            }
        }
    }

    private static let credentialKeys: Set<String> = [
        "password", "pass", "passwd", "pwd", "token", "session", "sessionid", "sid", "code", "csrf", "key",
        "apikey", "auth", "authorization", "secret", "cookie", "pairing", "pin",
    ]
    private static let credentialFragments = ["password", "passwd", "token", "csrf", "session", "secret", "passkey", "apikey"]

    static func isCredentialKey(_ name: String) -> Bool {
        let normalized = String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        if credentialKeys.contains(normalized) { return true }
        return credentialFragments.contains { normalized.contains($0) }
    }

    /// Attacker-supplied text shortened and stripped of control characters before auditing.
    static func printable(_ text: String) -> String {
        let cleaned = String(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.prefix(80).map(Character.init))
        return Redactor(maskIPAddresses: false).redact(cleaned)
    }

    // MARK: Responses

    static func json(_ status: Int, _ value: some Encodable,
                     headers: [(name: String, value: String)] = []) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let body = (try? encoder.encode(value)) ?? Data("{\"error\":\"Encoding failed.\"}".utf8)
        return HTTPResponse(status: status, headers: [("Content-Type", "application/json; charset=utf-8")] + headers,
                            body: body)
    }

    static func error(_ status: Int, _ message: String, headers: [(name: String, value: String)] = []) -> HTTPResponse {
        json(status, ["error": message], headers: headers)
    }

    // MARK: Auditing

    private func audit(_ event: String, _ context: RemoteRequestContext, detail: String, succeeded: Bool = false) async {
        await audit(event, address: context.remoteAddress, now: context.now, detail: detail, succeeded: succeeded)
    }

    private func audit(_ event: String, address: IPAddress, now: Date, detail: String, succeeded: Bool = false) async {
        await auditSink.record(RemoteAuditEvent(date: now, event: event, remoteAddress: address.description,
                                                detail: detail, succeeded: succeeded))
    }
}
