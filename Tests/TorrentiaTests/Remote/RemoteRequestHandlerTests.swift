import Foundation
import Testing
@testable import TorrentiaDomain
@testable import TorrentiaRemote

/// Security regression tests for the request pipeline, exercised as a pure function.
@Suite("Remote request pipeline")
struct RemoteRequestHandlerTests {
    typealias Name = RemoteAuditEvent.Name

    static let protectedEndpoints: [(String, String)] = [
        ("GET", "/api/session"),
        ("POST", "/api/logout"),
        ("GET", "/api/torrents"),
        ("GET", "/api/torrents?search=ubuntu"),
        ("GET", "/api/torrents/\(String(repeating: "a", count: 40))"),
        ("GET", "/api/stats"),
        ("POST", "/api/torrents/start"),
        ("POST", "/api/torrents/pause"),
        ("POST", "/api/torrents/remove"),
        ("POST", "/api/torrents/add"),
    ]

    static let commandBody = #"{"ids":["\#(String(repeating: "a", count: 40))"]}"#

    // MARK: Authentication bypass

    @Test(arguments: protectedEndpoints)
    func everyEndpointRequiresASession(method: String, path: String) async throws {
        let h = try await PipelineHarness.make()
        let response = await h.send(method, path, body: method == "POST" ? Self.commandBody : nil)
        #expect(response.status == 401)
        #expect(response.json?["error"] != nil)
        #expect(await h.audit.contains(Name.rejectedAuth))
        #expect(await h.dataSource.performed.isEmpty)
    }

    @Test(arguments: protectedEndpoints)
    func forgedTokenIsRejected(method: String, path: String) async throws {
        let h = try await PipelineHarness.make()
        _ = try await h.login()
        let forged = "torrentia_session=" + SecureRandom.token()
        let response = await h.send(method, path, body: method == "POST" ? Self.commandBody : nil,
                                    headers: ["Cookie": forged, "X-CSRF-Token": "whatever"])
        #expect(response.status == 401)
        #expect(await h.dataSource.performed.isEmpty)
    }

    @Test func expiredSessionIsRejected() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        #expect(await h.authed("GET", "/api/torrents", session: session).status == 200)
        let later = h.now.addingTimeInterval(8 * 3600 + 1)
        #expect(await h.authed("GET", "/api/torrents", session: session, at: later).status == 401)
        // Stays dead even if the clock goes back.
        #expect(await h.authed("GET", "/api/torrents", session: session).status == 401)
    }

    @Test func revokedSessionIsRejected() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let active = await h.credentials.activeSessions(now: h.now)
        #expect(active.count == 1)
        await h.credentials.revokeSession(id: active[0].id)
        #expect(await h.authed("GET", "/api/stats", session: session).status == 401)
    }

    @Test func sessionIsRejectedAfterLogout() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let logout = await h.authed("POST", "/api/logout", body: "{}", session: session)
        #expect(logout.status == 200)
        #expect(logout.header("Set-Cookie")?.contains("Max-Age=0") == true)
        #expect(await h.audit.contains(Name.logout))
        #expect(await h.authed("GET", "/api/torrents", session: session).status == 401)
        #expect(await h.authed("POST", "/api/torrents/start", body: Self.commandBody, session: session).status == 401)
    }

    @Test func wrongPasswordAndMissingPasswordFail() async throws {
        let h = try await PipelineHarness.make()
        let wrong = await h.send("POST", "/api/login", body: #"{"password":"not it at all"}"#)
        #expect(wrong.status == 401)
        #expect(wrong.header("Set-Cookie") == nil)
        #expect(await h.audit.contains(Name.loginFailure))

        let unset = try await PipelineHarness.make(setPassword: false)
        let response = await unset.send("POST", "/api/login", body: #"{"password":""}"#)
        #expect(response.status == 401)
        #expect(await unset.send("POST", "/api/login", body: "not json").status == 400)
    }

    @Test func loginSetsHardenedCookie() async throws {
        let h = try await PipelineHarness.make()
        let response = await h.send("POST", "/api/login", body: #"{"password":"\#(RemoteFixtures.password)"}"#)
        #expect(response.status == 200)
        let cookie = try #require(response.header("Set-Cookie"))
        #expect(cookie.hasPrefix("torrentia_session="))
        #expect(cookie.contains("; HttpOnly"))
        #expect(cookie.contains("; SameSite=Strict"))
        #expect(cookie.contains("; Path=/"))
        #expect(!cookie.contains("Secure"))
        let json = try #require(response.json)
        #expect((json["csrfToken"] as? String)?.count == 43)
        #expect(json["expires"] is String)
        #expect(await h.audit.contains(Name.loginSuccess))
    }

    @Test func tlsSessionsGetSecureCookies() async throws {
        let h = try await PipelineHarness.make(usesTLS: true)
        let response = await h.send("POST", "/api/login", body: #"{"password":"\#(RemoteFixtures.password)"}"#,
                                    headers: ["Origin": "https://localhost:47821"])
        #expect(response.status == 200)
        #expect(response.header("Set-Cookie")?.contains("; Secure") == true)
        // The http origin is foreign to a TLS server.
        let plain = await h.send("POST", "/api/login", body: #"{"password":"\#(RemoteFixtures.password)"}"#)
        #expect(plain.status == 403)
    }

    @Test func sessionEndpointReturnsCSRFTokenForReloads() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let response = await h.authed("GET", "/api/session", session: session)
        #expect(response.status == 200)
        #expect(response.json?["csrfToken"] as? String == session.csrf)
    }

    // MARK: CSRF

    @Test func missingCSRFTokenIsRejected() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let response = await h.authed("POST", "/api/torrents/start", body: Self.commandBody, session: session,
                                      extra: ["X-CSRF-Token": nil])
        #expect(response.status == 403)
        #expect(await h.audit.contains(Name.rejectedCSRF))
        #expect(await h.dataSource.performed.isEmpty)
    }

    @Test func wrongOrForeignCSRFTokenIsRejected() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let other = try await h.login()
        for token in ["", "wrong", other.csrf, session.csrf + "x", session.csrf.uppercased()] where token != session.csrf {
            let response = await h.authed("POST", "/api/torrents/pause", body: Self.commandBody, session: session,
                                          extra: ["X-CSRF-Token": token])
            #expect(response.status == 403, "token \(token) must be refused")
        }
        #expect(await h.dataSource.performed.isEmpty)
        let ok = await h.authed("POST", "/api/torrents/pause", body: Self.commandBody, session: session)
        #expect(ok.status == 200)
        #expect(await h.dataSource.performed == [.pause([RemoteFixtures.idA])])
    }

    @Test func logoutRequiresCSRF() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let response = await h.authed("POST", "/api/logout", body: "{}", session: session, extra: ["X-CSRF-Token": nil])
        #expect(response.status == 403)
        #expect(await h.authed("GET", "/api/torrents", session: session).status == 200)
    }

    // MARK: Host header (DNS rebinding)

    @Test(arguments: [
        "evil.com", "evil.com:47821", "localhost", "localhost:1234", "127.0.0.1:80", "localhost.evil.com:47821",
        "evil.com@localhost:47821", "localhost:47821@evil.com", "[::1]:1", "192.168.1.10:47821", "",
    ])
    func foreignHostIsRejected(host: String) async throws {
        let h = try await PipelineHarness.make()
        let response = await h.send("GET", "/", headers: ["Host": host])
        #expect(response.status == 421)
        #expect(await h.audit.contains(Name.rejectedHost))
        let session = try await h.login()
        let api = await h.authed("GET", "/api/torrents", session: session, extra: ["Host": host])
        #expect(api.status == 421)
        #expect(api.jsonArray == nil)
    }

    @Test func missingHostIsRejected() async throws {
        let h = try await PipelineHarness.make()
        let response = await h.send("GET", "/", headers: ["Host": nil])
        #expect(response.status == 421)
        #expect(await h.audit.contains(Name.rejectedHost))
    }

    @Test(arguments: ["localhost:47821", "127.0.0.1:47821", "[::1]:47821"])
    func loopbackHostsAreAccepted(host: String) async throws {
        let h = try await PipelineHarness.make()
        #expect(await h.send("GET", "/", headers: ["Host": host]).status == 200)
    }

    @Test func lanHostNamesOnlyWhenLANIsEnabled() async throws {
        let local = try await PipelineHarness.make(localAddresses: ["192.168.1.10"], hostNames: ["studio.local"])
        #expect(await local.send("GET", "/", headers: ["Host": "192.168.1.10:47821"]).status == 421)
        var configuration = RemoteAccessConfiguration.enabledLoopback
        configuration.allowLAN = true
        let lan = try await PipelineHarness.make(configuration: configuration, usesTLS: true,
                                                 localAddresses: ["192.168.1.10"], hostNames: ["studio.local"])
        #expect(await lan.send("GET", "/", headers: ["Host": "192.168.1.10:47821"], from: "192.168.1.20").status == 200)
        #expect(await lan.send("GET", "/", headers: ["Host": "studio.local:47821"], from: "192.168.1.20").status == 200)
        #expect(await lan.send("GET", "/", headers: ["Host": "evil.com:47821"], from: "192.168.1.20").status == 421)
    }

    // MARK: Origin / cross-site

    @Test(arguments: [
        "http://evil.com", "http://localhost:47822", "https://localhost:47821", "null", "http://localhost",
        "http://127.0.0.1:47821", "http://localhost:47821.evil.com",
    ])
    func foreignOriginOnPostIsRejected(origin: String) async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let response = await h.authed("POST", "/api/torrents/start", body: Self.commandBody, session: session,
                                      extra: ["Origin": origin])
        #expect(response.status == 403)
        #expect(await h.audit.contains(Name.rejectedOrigin))
        #expect(await h.dataSource.performed.isEmpty)
        let login = await h.send("POST", "/api/login", body: #"{"password":"\#(RemoteFixtures.password)"}"#,
                                 headers: ["Origin": origin])
        #expect(login.status == 403)
        #expect(login.header("Set-Cookie") == nil)
    }

    @Test func postWithoutOriginFallsBackToReferer() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let none = await h.authed("POST", "/api/torrents/start", body: Self.commandBody, session: session,
                                  extra: ["Origin": nil])
        #expect(none.status == 403)
        let foreign = await h.authed("POST", "/api/torrents/start", body: Self.commandBody, session: session,
                                     extra: ["Origin": nil, "Referer": "http://evil.com/page?x=1"])
        #expect(foreign.status == 403)
        let same = await h.authed("POST", "/api/torrents/start", body: Self.commandBody, session: session,
                                  extra: ["Origin": nil, "Referer": "http://localhost:47821/index.html"])
        #expect(same.status == 200)
    }

    @Test func crossOriginReadsAreRefused() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let foreignOrigin = await h.authed("GET", "/api/torrents", session: session, extra: ["Origin": "http://evil.com"])
        #expect(foreignOrigin.status == 403)
        let crossSite = await h.authed("GET", "/api/torrents", session: session, extra: ["Sec-Fetch-Site": "cross-site"])
        #expect(crossSite.status == 403)
        let sameSite = await h.authed("GET", "/api/torrents", session: session, extra: ["Sec-Fetch-Site": "same-site"])
        #expect(sameSite.status == 403)
        let sameOrigin = await h.authed("GET", "/api/torrents", session: session, extra: ["Sec-Fetch-Site": "same-origin"])
        #expect(sameOrigin.status == 200)
    }

    @Test func apiRequiresCustomHeaderEvenWithCookie() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        for value: String? in [nil, "0", "true", ""] {
            let response = await h.authed("GET", "/api/torrents", session: session, extra: ["X-Torrentia-Request": value])
            #expect(response.status == 403)
            #expect(response.jsonArray == nil)
        }
        #expect(await h.audit.contains(Name.rejectedHeader))
    }

    @Test func preflightIsRefused() async throws {
        let h = try await PipelineHarness.make()
        let response = await h.send("OPTIONS", "/api/torrents", headers: [
            "Origin": "http://evil.com", "Access-Control-Request-Method": "POST",
            "Access-Control-Request-Headers": "x-torrentia-request, x-csrf-token",
        ])
        #expect(response.status == 403)
        #expect(response.header("Access-Control-Allow-Origin") == nil)
        #expect(await h.send("OPTIONS", "/").status == 403)
    }

    @Test func formPostsAreRefused() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let response = await h.authed("POST", "/api/torrents/start", body: "ids=aaaa", session: session,
                                      extra: ["Content-Type": "application/x-www-form-urlencoded"])
        #expect(response.status == 415)
        let plain = await h.authed("POST", "/api/torrents/start", body: Self.commandBody, session: session,
                                   extra: ["Content-Type": "text/plain"])
        #expect(plain.status == 415)
        #expect(await h.dataSource.performed.isEmpty)
    }

    @Test func noResponseEverCarriesCORSHeaders() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        var responses = [
            await h.send("GET", "/"),
            await h.send("GET", "/api/torrents"),
            await h.send("GET", "/nope"),
            await h.send("GET", "/", headers: ["Host": "evil.com"]),
            await h.send("OPTIONS", "/api/torrents", headers: ["Origin": "http://evil.com"]),
            await h.authed("GET", "/api/torrents", session: session, extra: ["Origin": "http://localhost:47821"]),
        ]
        responses.append(await h.authed("GET", "/api/stats", session: session))
        for response in responses {
            let serialized = String(decoding: response.serialized(), as: UTF8.self).lowercased()
            #expect(!serialized.contains("access-control-allow"))
        }
    }

    // MARK: Path traversal

    @Test(arguments: [
        "/../etc/passwd", "/%2e%2e/", "/%2e%2e/%2e%2e/etc/passwd", "/..%2f", "/..%2fetc%2fpasswd", "/app.js/../..",
        "/app.js/../../etc/passwd", "/..\\..\\etc\\passwd", "/app.js%00", "/.%2e/", "/%252e%252e/", "//etc/passwd",
        "/etc/passwd", "/index.html/", "/./index.html", "/%5c..%5c", "/Remote/WebUI/WebAssets.swift",
        "/api/../app.js", "/api/torrents/../../etc/passwd", "/..", "/.", "/app.JS", "/INDEX.HTML",
    ])
    func traversalAndUnknownPathsAre404(path: String) async throws {
        let h = try await PipelineHarness.make()
        let response = await h.send("GET", path)
        #expect(response.status == 404, "\(path) → \(response.status)")
        #expect(!response.text.contains("root:"))
        #expect(!response.text.contains("<html"))
    }

    @Test func staticAssetsAreServedFromTheEmbeddedMap() async throws {
        let h = try await PipelineHarness.make()
        let index = await h.send("GET", "/")
        #expect(index.status == 200)
        #expect(index.header("Content-Type") == "text/html; charset=utf-8")
        #expect(index.text.contains("Torrentia Remote"))
        #expect(await h.send("GET", "/index.html").body == index.body)
        #expect(await h.send("GET", "/app.js").header("Content-Type") == "text/javascript; charset=utf-8")
        #expect(await h.send("GET", "/app.css").header("Content-Type") == "text/css; charset=utf-8")
        #expect(await h.send("GET", "/icon.svg").header("Content-Type") == "image/svg+xml")
        #expect(await h.send("POST", "/", body: "{}").status == 405)
    }

    @Test func webUIHasNoInlineCodeAndSendsRequiredHeaders() {
        let html = WebAssets.indexHTML
        #expect(!html.contains("<script>"))
        #expect(!html.contains("<style"))
        #expect(!html.contains(" style="))
        #expect(!html.contains("onclick"))
        #expect(!html.contains("src=\"http"))
        #expect(!html.contains("href=\"http"))
        #expect(!html.contains("src=\"//"))
        let js = WebAssets.appJS
        #expect(js.contains("'X-Torrentia-Request': '1'"))
        #expect(js.contains("X-CSRF-Token"))
        #expect(js.contains("credentials: 'same-origin'"))
        #expect(js.contains("document.hidden"))
        #expect(!js.contains("innerHTML"))
        #expect(!js.contains("eval("))
        #expect(WebAssets.appCSS.contains("color-scheme: dark;"))
        #expect(!WebAssets.appCSS.contains("prefers-color-scheme"))
        #expect(WebAssets.appCSS.contains("prefers-reduced-motion"))
    }

    // MARK: Credentials in URLs

    @Test(arguments: [
        "/api/torrents?password=hunter2", "/api/torrents?pass=x", "/api/torrents?token=abc", "/api/torrents?session=abc",
        "/api/torrents?code=12345678", "/api/torrents?csrf=abc", "/api/torrents?key=abc", "/api/torrents?api_key=abc",
        "/api/torrents?search=x&Password=y", "/?access_token=abc", "/index.html?torrentia_session=abc",
        "/api/login?password=hunter2", "/api/pair?code=12345678", "/api/torrents?X-CSRF-Token=abc", "/?pass%77ord=x",
    ])
    func credentialsInURLAreRejected(target: String) async throws {
        let h = try await PipelineHarness.make()
        let method = target.hasPrefix("/api/login") || target.hasPrefix("/api/pair") ? "POST" : "GET"
        let response = await h.send(method, target, body: method == "POST" ? "{}" : nil)
        #expect(response.status == 400, "\(target) → \(response.status)")
        #expect(await h.audit.contains(Name.rejectedCredentialsInURL))
        // The rejected value must not be echoed into the audit log.
        let details = await h.audit.events.map(\.detail).joined(separator: "\n")
        #expect(!details.contains("hunter2"))
        #expect(!details.contains("12345678"))
    }

    @Test func loginViaQueryStringDoesNotWork() async throws {
        let h = try await PipelineHarness.make()
        let response = await h.send("POST", "/api/login?password=\(RemoteFixtures.password)", body: "{}")
        #expect(response.status == 400)
        #expect(response.header("Set-Cookie") == nil)
    }

    // MARK: Brute force

    @Test func sixthBadPasswordIsThrottled() async throws {
        let h = try await PipelineHarness.make()
        for attempt in 1...5 {
            let response = await h.send("POST", "/api/login", body: #"{"password":"guess number \#(attempt)"}"#,
                                        at: h.now.addingTimeInterval(Double(attempt)))
            #expect(response.status == 401)
        }
        let sixth = await h.send("POST", "/api/login", body: #"{"password":"guess number 6"}"#,
                                 at: h.now.addingTimeInterval(6))
        #expect(sixth.status == 429)
        let retryAfter = try #require(sixth.header("Retry-After").flatMap(Int.init))
        #expect(retryAfter > 0 && retryAfter <= 60)
        // Even the right password is refused while throttled, so guessing gains nothing.
        let right = await h.send("POST", "/api/login", body: #"{"password":"\#(RemoteFixtures.password)"}"#,
                                 at: h.now.addingTimeInterval(7))
        #expect(right.status == 429)
        #expect(await h.audit.contains(Name.throttled))
        // Another address is unaffected.
        #expect(try await h.login(from: "127.0.0.2", at: h.now.addingTimeInterval(8)).csrf.isEmpty == false)
    }

    @Test func backoffGrowsExponentiallyAndCaps() {
        var throttle = LoginThrottle()
        let start = Date(timeIntervalSince1970: 0)
        var now = start
        for _ in 0..<5 { throttle.recordFailure(address: "a", now: now) }
        #expect(throttle.check(address: "a", now: now) == .throttled(retryAfter: 60))
        now += 61
        #expect(throttle.check(address: "a", now: now) == .allowed)
        throttle.recordFailure(address: "a", now: now)
        #expect(throttle.check(address: "a", now: now) == .throttled(retryAfter: 120))
        for _ in 0..<10 { throttle.recordFailure(address: "a", now: now) }
        #expect(throttle.check(address: "a", now: now) == .throttled(retryAfter: 3600))
        throttle.recordSuccess(address: "a")
        #expect(throttle.check(address: "a", now: now) == .allowed)
    }

    @Test func successfulLoginResetsTheCounter() async throws {
        let h = try await PipelineHarness.make()
        var t = h.now
        for _ in 1...4 {
            t += 1
            #expect(await h.send("POST", "/api/login", body: #"{"password":"wrong password"}"#, at: t).status == 401)
        }
        t += 1
        _ = try await h.login(at: t)
        for _ in 1...4 {
            t += 1
            #expect(await h.send("POST", "/api/login", body: #"{"password":"wrong password"}"#, at: t).status == 401)
        }
        t += 1
        #expect(try await h.login(at: t).cookie.isEmpty == false)
    }

    @Test func throttleLiftsAfterRetryAfter() async throws {
        let h = try await PipelineHarness.make()
        for attempt in 1...5 {
            _ = await h.send("POST", "/api/login", body: #"{"password":"nope nope"}"#,
                             at: h.now.addingTimeInterval(Double(attempt)))
        }
        #expect(await h.send("POST", "/api/login", body: #"{"password":"x"}"#, at: h.now.addingTimeInterval(30)).status == 429)
        #expect(try await h.login(at: h.now.addingTimeInterval(70)).csrf.isEmpty == false)
    }

    @Test func globalCapResistsDistributedGuessing() async throws {
        let h = try await PipelineHarness.make()
        for index in 0..<20 {
            let response = await h.send("POST", "/api/login", body: #"{"password":"distributed guess"}"#,
                                        from: "127.0.1.\(index + 1)", at: h.now.addingTimeInterval(Double(index)))
            #expect(response.status == 401)
        }
        let fresh = await h.send("POST", "/api/login", body: #"{"password":"\#(RemoteFixtures.password)"}"#,
                                 from: "127.0.2.1", at: h.now.addingTimeInterval(21))
        #expect(fresh.status == 429)
        #expect(fresh.header("Retry-After") != nil)
    }

    @Test func pairingGuessesShareTheThrottle() async throws {
        let h = try await PipelineHarness.make()
        let pairing = await h.credentials.createPairingCode(now: h.now)
        let wrong = pairing.code == "0000-0000" ? "0000-0001" : "0000-0000"
        for attempt in 1...5 {
            let response = await h.send("POST", "/api/pair", body: #"{"code":"\#(wrong)"}"#,
                                        at: h.now.addingTimeInterval(Double(attempt)))
            #expect(response.status == 401)
        }
        let sixth = await h.send("POST", "/api/pair", body: #"{"code":"\#(pairing.code)"}"#, at: h.now.addingTimeInterval(6))
        #expect(sixth.status == 429)
    }

    // MARK: Pairing and replay

    @Test func pairingCodeWorksOnce() async throws {
        let h = try await PipelineHarness.make()
        let pairing = await h.credentials.createPairingCode(now: h.now)
        let first = await h.send("POST", "/api/pair", body: #"{"code":"\#(pairing.code)"}"#)
        #expect(first.status == 200)
        #expect(first.header("Set-Cookie")?.hasPrefix("torrentia_session=") == true)
        #expect(await h.audit.contains(Name.pairingRedeemed))
        let replay = await h.send("POST", "/api/pair", body: #"{"code":"\#(pairing.code)"}"#, from: "127.0.0.3")
        #expect(replay.status == 401)
        #expect(replay.header("Set-Cookie") == nil)
    }

    @Test func expiredPairingCodeIsRejected() async throws {
        let h = try await PipelineHarness.make()
        let pairing = await h.credentials.createPairingCode(now: h.now)
        let response = await h.send("POST", "/api/pair", body: #"{"code":"\#(pairing.code)"}"#,
                                    at: h.now.addingTimeInterval(301))
        #expect(response.status == 401)
    }

    // MARK: Source address

    @Test func nonLoopbackClientsAreDroppedWhenLANIsOff() async throws {
        let h = try await PipelineHarness.make()
        for address in ["192.168.1.20", "10.0.0.5", "8.8.8.8", "fd00::5"] {
            let response = await h.send("GET", "/", from: address)
            #expect(response.dropConnection)
            #expect(response.status == 403)
            #expect(response.body.isEmpty)
        }
        #expect(await h.audit.contains(Name.rejectedIP))
        #expect(await h.handler.admitConnection(from: IPAddress("192.168.1.20")!) == false)
        #expect(await h.handler.admitConnection(from: IPAddress("127.0.0.1")!))
    }

    @Test func lanClientsMustBeInsideAllowedNetworks() async throws {
        var configuration = RemoteAccessConfiguration.enabledLoopback
        configuration.allowLAN = true
        configuration.allowedNetworks = ["192.168.7.0/24"]
        let h = try await PipelineHarness.make(configuration: configuration, usesTLS: true)
        let ok = await h.send("GET", "/", from: "192.168.7.9")
        #expect(ok.status == 200)
        let outside = await h.send("GET", "/", from: "192.168.8.9")
        #expect(outside.dropConnection)
        let cgnat = await h.send("GET", "/", from: "100.64.3.3")
        #expect(cgnat.dropConnection)
    }

    @Test func lanClientsCanReachOnlyTheLoginSurfaceWithoutASession() async throws {
        var configuration = RemoteAccessConfiguration.enabledLoopback
        configuration.allowLAN = true
        let h = try await PipelineHarness.make(configuration: configuration, usesTLS: true)
        let lanAddress = "192.168.1.30"
        #expect(await h.send("GET", "/", from: lanAddress).status == 200)
        #expect(await h.send("GET", "/app.js", from: lanAddress).status == 200)
        #expect(await h.send("GET", "/api/torrents", from: lanAddress).status == 401)
        #expect(await h.send("GET", "/api/stats", from: lanAddress).status == 401)
        let login = await h.send("POST", "/api/login", body: #"{"password":"\#(RemoteFixtures.password)"}"#,
                                 headers: ["Origin": "https://localhost:47821"], from: lanAddress)
        #expect(login.status == 200)
    }

    // MARK: Security headers

    @Test func everyResponseCarriesSecurityHeaders() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let responses = [
            await h.send("GET", "/"),
            await h.send("GET", "/app.js"),
            await h.send("GET", "/missing"),
            await h.send("GET", "/api/torrents"),
            await h.send("GET", "/", headers: ["Host": "evil.com"]),
            await h.authed("GET", "/api/torrents", session: session),
            await h.authed("POST", "/api/torrents/start", body: "{", session: session),
            await h.handler.malformed(status: 431, message: "x", context: RemoteRequestContext(remoteAddress: IPAddress("127.0.0.1")!)),
        ]
        for response in responses {
            let headers = Dictionary(response.finalHeaders.map { ($0.name.lowercased(), $0.value) },
                                     uniquingKeysWith: { first, _ in first })
            #expect(headers["content-security-policy"] == HTTPResponse.contentSecurityPolicy)
            #expect(headers["content-security-policy"]?.contains("frame-ancestors 'none'") == true)
            #expect(headers["x-content-type-options"] == "nosniff")
            #expect(headers["referrer-policy"] == "no-referrer")
            #expect(headers["x-frame-options"] == "DENY")
            #expect(headers["cache-control"] == "no-store")
            #expect(headers["cross-origin-resource-policy"] == "same-origin")
            #expect(headers["cross-origin-opener-policy"] == "same-origin")
            #expect(headers["connection"] == "close")
        }
    }

    // MARK: API behaviour

    @Test func listsAndSearchesTorrents() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let all = await h.authed("GET", "/api/torrents", session: session)
        #expect(all.status == 200)
        let rows = try #require(all.jsonArray)
        #expect(rows.count == 3)
        let first = rows[0]
        #expect(first["id"] as? String == RemoteFixtures.idA.rawValue)
        #expect(first["state"] as? String == "downloading")
        #expect(first["peers"] as? Int == 12)
        #expect(first["eta"] as? Double == 1160)
        #expect(first.keys.contains("error"))
        #expect(first["error"] is NSNull)
        #expect(rows[1]["ratio"] as? Double == 2)
        #expect(rows[2]["eta"] is NSNull)
        #expect(rows[2]["error"] as? String == "Disk full at /Users/someone/Data")

        let filtered = await h.authed("GET", "/api/torrents?search=BUNNY", session: session)
        #expect(filtered.jsonArray?.map { $0["name"] as? String } == ["Big Buck Bunny"])
        let encoded = await h.authed("GET", "/api/torrents?search=big%20buck", session: session)
        #expect(encoded.jsonArray?.count == 1)
        let none = await h.authed("GET", "/api/torrents?search=zzz", session: session)
        #expect(none.jsonArray?.isEmpty == true)
        let long = await h.authed("GET", "/api/torrents?search=" + String(repeating: "a", count: 300), session: session)
        #expect(long.status == 400)
    }

    @Test func detailIsRedactedAnd404sForUnknownIDs() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let detail = await h.authed("GET", "/api/torrents/\(RemoteFixtures.idA.rawValue)", session: session)
        #expect(detail.status == 200)
        let json = try #require(detail.json)
        #expect(json["savePath"] as? String == "Linux")
        #expect(!detail.text.contains("/Users/someone"))
        #expect(!detail.text.contains("passkey"))
        #expect(!detail.text.contains("0123456789abcdef0123456789"))
        let trackers = try #require(json["trackers"] as? [[String: Any]])
        #expect(trackers.first?["host"] as? String == "tracker.example.org")

        let unknown = await h.authed("GET", "/api/torrents/\(String(repeating: "e", count: 40))", session: session)
        #expect(unknown.status == 404)
        let malformed = await h.authed("GET", "/api/torrents/not-an-id", session: session)
        #expect(malformed.status == 404)
        let nested = await h.authed("GET", "/api/torrents/\(RemoteFixtures.idA.rawValue)/files", session: session)
        #expect(nested.status == 404)
    }

    @Test func statsSummariseTheSession() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let stats = try #require(await h.authed("GET", "/api/stats", session: session).json)
        #expect(stats["downloadRate"] as? Int == 1_480_000)   // payload, not the 1.5 MB/s total
        #expect(stats["dhtNodes"] as? Int == 312)
        let counts = try #require(stats["torrents"] as? [String: Int])
        #expect(counts["total"] == 3)
        #expect(counts["downloading"] == 1)
        #expect(counts["seeding"] == 1)
        #expect(counts["paused"] == 1)
    }

    @Test func startPauseAndRemoveCommands() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let ids = #"["\#(RemoteFixtures.idA.rawValue)","\#(RemoteFixtures.idB.rawValue.uppercased())","\#(RemoteFixtures.idA.rawValue)"]"#
        #expect(await h.authed("POST", "/api/torrents/start", body: #"{"ids":\#(ids)}"#, session: session).status == 200)
        #expect(await h.authed("POST", "/api/torrents/pause", body: #"{"ids":\#(ids)}"#, session: session).status == 200)
        #expect(await h.authed("POST", "/api/torrents/remove", body: #"{"ids":\#(ids)}"#, session: session).status == 200)
        #expect(await h.dataSource.performed == [
            .start([RemoteFixtures.idA, RemoteFixtures.idB]),
            .pause([RemoteFixtures.idA, RemoteFixtures.idB]),
            .remove([RemoteFixtures.idA, RemoteFixtures.idB], deleteData: false),
        ])
        let names = await h.audit.names()
        #expect(names.contains("command.start"))
        #expect(names.contains("command.pause"))
        #expect(names.contains("command.remove"))
    }

    @Test func deletingDataNeedsExplicitConfirmation() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let id = RemoteFixtures.idC.rawValue
        let unconfirmed = await h.authed("POST", "/api/torrents/remove", body: #"{"ids":["\#(id)"],"deleteData":true}"#,
                                         session: session)
        #expect(unconfirmed.status == 422)
        let wrongWord = await h.authed("POST", "/api/torrents/remove",
                                       body: #"{"ids":["\#(id)"],"deleteData":true,"confirm":"yes"}"#, session: session)
        #expect(wrongWord.status == 422)
        #expect(await h.dataSource.performed.isEmpty)
        let confirmed = await h.authed("POST", "/api/torrents/remove",
                                       body: #"{"ids":["\#(id)"],"deleteData":true,"confirm":"delete"}"#, session: session)
        #expect(confirmed.status == 200)
        #expect(await h.dataSource.performed == [.remove([RemoteFixtures.idC], deleteData: true)])
    }

    @Test(arguments: [
        #"{"ids":[]}"#, #"{"ids":["xyz"]}"#, #"{"ids":["aaaa"]}"#, #"{"ids":"aaaa"}"#, #"{}"#, "not json",
        #"{"ids":["\#(String(repeating: "g", count: 40))"]}"#,
    ])
    func invalidCommandBodiesAreRejected(body: String) async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let response = await h.authed("POST", "/api/torrents/start", body: body, session: session)
        #expect(response.status == 400)
        #expect(await h.dataSource.performed.isEmpty)
    }

    @Test func addValidatesInput() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        func add(_ body: String) async -> Int {
            await h.authed("POST", "/api/torrents/add", body: body, session: session).status
        }
        #expect(await add(#"{"magnet":"\#(RemoteFixtures.magnet)"}"#) == 200)
        #expect(await add(#"{"magnet":"magnet:?dn=nohash"}"#) == 400)
        #expect(await add(#"{"magnet":"https://example.com/a.torrent"}"#) == 400)
        #expect(await add(#"{"url":"https://example.com/a.torrent"}"#) == 200)
        #expect(await add(#"{"url":"http://example.com/a.torrent"}"#) == 400)
        #expect(await add(#"{"url":"file:///etc/passwd"}"#) == 400)
        #expect(await add(#"{"url":"https://user:pass@example.com/a.torrent"}"#) == 400)
        #expect(await add(#"{"url":"javascript:alert(1)"}"#) == 400)
        let torrent = Data("d8:announce3:foo4:infod4:name1:xee".utf8).base64EncodedString()
        #expect(await add(#"{"torrentBase64":"\#(torrent)"}"#) == 200)
        let notTorrent = Data("<html>".utf8).base64EncodedString()
        #expect(await add(#"{"torrentBase64":"\#(notTorrent)"}"#) == 400)
        #expect(await add(#"{"torrentBase64":"!!!"}"#) == 400)
        #expect(await add(#"{"magnet":"\#(RemoteFixtures.magnet)","url":"https://example.com/a.torrent"}"#) == 400)
        #expect(await add("{}") == 400)

        let performed = await h.dataSource.performed
        #expect(performed.count == 3)
        #expect(performed[0] == .addMagnet(RemoteFixtures.magnet))
        #expect(performed[1] == .addTorrentURL(URL(string: "https://example.com/a.torrent")!))
        #expect(performed[2] == .addTorrentFile(Data("d8:announce3:foo4:infod4:name1:xee".utf8)))
        #expect(await h.audit.names().filter { $0 == "command.add" }.count == 3)
    }

    @Test func commandFailuresAreReportedAndAudited() async throws {
        struct Failure: LocalizedError { var errorDescription: String? { "Engine is busy" } }
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        await h.dataSource.setFailure(Failure())
        let response = await h.authed("POST", "/api/torrents/start", body: Self.commandBody, session: session)
        #expect(response.status == 500)
        #expect(response.json?["error"] as? String == "Engine is busy")
        let event = await h.audit.events.last
        #expect(event?.event == "command.start")
        #expect(event?.succeeded == false)
    }

    @Test func wrongMethodsAndUnknownRoutes() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        #expect(await h.authed("GET", "/api/torrents/start", session: session).status == 405)
        #expect(await h.authed("POST", "/api/torrents", body: "{}", session: session).status == 405)
        #expect(await h.authed("DELETE", "/api/torrents", session: session).status == 405)
        #expect(await h.authed("GET", "/api/unknown", session: session).status == 404)
        #expect(await h.send("GET", "/api/login").status == 405)
    }

    // MARK: Audit hygiene

    @Test func auditNeverContainsSecrets() async throws {
        let h = try await PipelineHarness.make()
        let session = try await h.login()
        let pairing = await h.credentials.createPairingCode(now: h.now)
        _ = await h.send("POST", "/api/pair", body: #"{"code":"\#(pairing.code)"}"#)
        _ = await h.send("POST", "/api/login", body: #"{"password":"secret-guess-value"}"#)
        _ = await h.authed("POST", "/api/torrents/start", body: Self.commandBody, session: session, extra: ["X-CSRF-Token": "bad"])
        _ = await h.authed("POST", "/api/torrents/add", body: #"{"url":"https://tracker.example/dl.torrent?passkey=abcdef"}"#,
                           session: session)
        _ = await h.send("GET", "/", headers: ["Host": "evil.com/?token=leak"])
        _ = await h.authed("POST", "/api/logout", body: "{}", session: session)

        let events = await h.audit.events
        #expect(events.count >= 6)
        let everything = events.map { "\($0.event) \($0.detail) \($0.remoteAddress)" }.joined(separator: "\n")
        let token = session.cookie.replacingOccurrences(of: "torrentia_session=", with: "")
        for secret in [RemoteFixtures.password, "secret-guess-value", token, session.csrf, pairing.code,
                       pairing.code.replacingOccurrences(of: "-", with: ""), "passkey=abcdef", "abcdef", "leak"] {
            #expect(!everything.contains(secret), "audit leaked \(secret)")
        }
        #expect(events.allSatisfy { $0.remoteAddress == "127.0.0.1" })
    }

    @Test func pathSafetyAndCredentialKeyHelpers() {
        #expect(RemoteRequestHandler.isSafePath("/api/torrents"))
        #expect(!RemoteRequestHandler.isSafePath("/api/%74orrents"))
        #expect(!RemoteRequestHandler.isSafePath("api"))
        #expect(!RemoteRequestHandler.isSafePath("/" + String(repeating: "a", count: 600)))
        #expect(RemoteRequestHandler.isCredentialKey("session_id"))
        #expect(RemoteRequestHandler.isCredentialKey("PassKey"))
        #expect(!RemoteRequestHandler.isCredentialKey("search"))
    }
}
