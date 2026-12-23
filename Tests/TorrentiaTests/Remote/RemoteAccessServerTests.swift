import Foundation
import Testing
@testable import TorrentiaDomain
@testable import TorrentiaRemote

/// End-to-end tests: a real listener on 127.0.0.1 with an ephemeral port, driven with raw
/// bytes so the tests can send what browsers never would.
@Suite("Remote server end to end")
struct RemoteAccessServerTests {
    struct Running {
        let server: RemoteAccessServer
        let status: RemoteServerStatus
        let credentials: RemoteCredentialManager
        let dataSource: MockRemoteDataSource
        let audit: RecordingAuditSink
        var port: Int { status.boundPort }
        var host: String { "127.0.0.1:\(port)" }
        var origin: String { "\(status.usesTLS ? "https" : "http")://\(host)" }
    }

    private func startServer(tls: Bool = false, timeout: TimeInterval? = nil) async throws -> Running {
        // Created here so the non-Sendable identity is a fresh value handed off to the server.
        let identity = tls ? try TestIdentity.make() : nil
        var configuration = RemoteAccessConfiguration.enabledLoopback
        configuration.port = 0
        let credentials = RemoteCredentialManager(storage: InMemoryRemoteSecretStorage())
        try await credentials.setPassword(RemoteFixtures.password)
        let dataSource = MockRemoteDataSource()
        let audit = RecordingAuditSink()
        let server = RemoteAccessServer(configuration: configuration, credentials: credentials, dataSource: dataSource,
                                        audit: audit, tlsIdentity: identity)
        if let timeout { await server.setRequestTimeout(timeout) }
        let status = try await server.start()
        return Running(server: server, status: status, credentials: credentials, dataSource: dataSource, audit: audit)
    }

    // MARK: Start-up policy

    @Test func refusesToStartWhenDisabled() async throws {
        let server = RemoteAccessServer(configuration: RemoteAccessConfiguration(),
                                        credentials: RemoteCredentialManager(storage: InMemoryRemoteSecretStorage()),
                                        dataSource: MockRemoteDataSource(), audit: RecordingAuditSink(), tlsIdentity: nil)
        await #expect(throws: RemoteServerError.disabled) { try await server.start() }
        #expect(await server.status().isRunning == false)
    }

    @Test func refusesLANWithoutTLS() async throws {
        var configuration = RemoteAccessConfiguration.enabledLoopback
        configuration.allowLAN = true
        configuration.port = 0
        let server = RemoteAccessServer(configuration: configuration,
                                        credentials: RemoteCredentialManager(storage: InMemoryRemoteSecretStorage()),
                                        dataSource: MockRemoteDataSource(), audit: RecordingAuditSink(), tlsIdentity: nil)
        await #expect(throws: RemoteServerError.tlsRequiredForLAN) { try await server.start() }
        #expect(await server.status().isRunning == false)
    }

    @Test func refusesInvalidConfiguration() async throws {
        var configuration = RemoteAccessConfiguration.enabledLoopback
        configuration.allowedNetworks = ["bogus"]
        let server = RemoteAccessServer(configuration: configuration,
                                        credentials: RemoteCredentialManager(storage: InMemoryRemoteSecretStorage()),
                                        dataSource: MockRemoteDataSource(), audit: RecordingAuditSink(), tlsIdentity: nil)
        do {
            _ = try await server.start()
            Issue.record("Expected invalid configuration")
        } catch let error as RemoteServerError {
            guard case .invalidConfiguration(let problems) = error else {
                Issue.record("Unexpected \(error)")
                return
            }
            #expect(problems.count == 1)
        }
    }

    @Test func reportsBindFailure() async throws {
        let first = try await startServer()
        defer { Task { await first.server.stop() } }
        var configuration = RemoteAccessConfiguration.enabledLoopback
        configuration.port = first.port
        let second = RemoteAccessServer(configuration: configuration,
                                        credentials: RemoteCredentialManager(storage: InMemoryRemoteSecretStorage()),
                                        dataSource: MockRemoteDataSource(), audit: RecordingAuditSink(), tlsIdentity: nil)
        do {
            _ = try await second.start()
            Issue.record("A second listener on the same port should fail")
            await second.stop()
        } catch let error as RemoteServerError {
            guard case .bindFailed = error else {
                Issue.record("Unexpected \(error)")
                return
            }
            #expect(await second.status().lastError != nil)
        }
    }

    @Test func startsOnLoopbackAndStops() async throws {
        let running = try await startServer()
        #expect(running.status.isRunning)
        #expect(running.port > 0)
        #expect(running.status.usesTLS == false)
        #expect(running.status.allowsLAN == false)
        #expect(running.status.urls.contains("http://127.0.0.1:\(running.port)"))
        #expect(running.status.urls.allSatisfy { $0.contains("127.0.0.1") || $0.contains("localhost") })
        #expect(await running.audit.contains(RemoteAuditEvent.Name.serverStarted))
        await running.server.stop()
        #expect(await running.server.status().isRunning == false)
        try await Task.sleep(for: .milliseconds(200))
        let after = try? await RawHTTP.exchange(port: running.port, bytes: Data("GET / HTTP/1.1\r\n\r\n".utf8), timeout: 2)
        #expect(after == nil || after?.isEmpty == true)
    }

    @Test func listenerIsNotReachableOnOtherInterfaces() async throws {
        let running = try await startServer()
        defer { Task { await running.server.stop() } }
        let external = LocalInterfaces.addresses().first { $0.family == .v4 && !$0.isLoopback }
        guard let external else { return } // No non-loopback IPv4 address on this machine.
        await #expect(throws: (any Error).self) {
            _ = try await RawHTTP.exchange(host: external.description, port: running.port,
                                           bytes: Data("GET / HTTP/1.1\r\nHost: x\r\n\r\n".utf8), timeout: 3)
        }
    }

    // MARK: Raw HTTP

    @Test func servesTheWebUI() async throws {
        let running = try await startServer()
        defer { Task { await running.server.stop() } }
        let response = try #require(try await RawHTTP.request(port: running.port,
                                                              "GET / HTTP/1.1\r\nHost: \(running.host)\r\n\r\n"))
        #expect(response.status == 200)
        #expect(response.text.contains("<title>Torrentia Remote</title>"))
        #expect(response.header("Content-Security-Policy") == HTTPResponse.contentSecurityPolicy)
        #expect(response.header("Connection") == "close")
        #expect(response.header("Content-Length") == String(response.body.count))
        #expect(response.header("Access-Control-Allow-Origin") == nil)
    }

    @Test(arguments: [
        "Host: evil.com\r\n",
        "Host: evil.com:{port}\r\n",
        "Host: 127.0.0.1:1\r\n",
        "",
        "Host: 127.0.0.1:{port}\r\nHost: evil.com\r\n",
    ])
    func hostHeaderAttacks(hostLines: String) async throws {
        let running = try await startServer()
        defer { Task { await running.server.stop() } }
        let lines = hostLines.replacingOccurrences(of: "{port}", with: String(running.port))
        let response = try #require(try await RawHTTP.request(port: running.port, "GET /api/session HTTP/1.1\r\n\(lines)X-Torrentia-Request: 1\r\n\r\n"))
        #expect(response.status == 421 || response.status == 400)
        #expect(!response.text.contains("csrfToken"))
    }

    @Test(arguments: [
        "/../etc/passwd", "/%2e%2e/%2e%2e/etc/passwd", "/..%2f..%2fetc%2fpasswd", "/app.js/../../etc/passwd",
        "/..\\..\\etc\\passwd", "/%2e%2e%5c", "/%00", "/icon.svg%2f..",
    ])
    func traversalOverTheWire(path: String) async throws {
        let running = try await startServer()
        defer { Task { await running.server.stop() } }
        let response = try #require(try await RawHTTP.request(port: running.port, "GET \(path) HTTP/1.1\r\nHost: \(running.host)\r\n\r\n"))
        #expect(response.status == 404 || response.status == 400)
        #expect(!response.text.contains("root:"))
    }

    @Test func preflightOverTheWire() async throws {
        let running = try await startServer()
        defer { Task { await running.server.stop() } }
        let response = try #require(try await RawHTTP.request(port: running.port, """
            OPTIONS /api/torrents HTTP/1.1\r\nHost: \(running.host)\r\nOrigin: http://evil.com\r\n\
            Access-Control-Request-Method: POST\r\n\r\n
            """))
        #expect(response.status == 403)
        #expect(response.header("Access-Control-Allow-Origin") == nil)
        #expect(response.header("Access-Control-Allow-Methods") == nil)
    }

    @Test func fullSessionLifecycleOverTheWire() async throws {
        let running = try await startServer()
        defer { Task { await running.server.stop() } }
        let body = #"{"password":"\#(RemoteFixtures.password)"}"#
        let login = try #require(try await RawHTTP.request(port: running.port, """
            POST /api/login HTTP/1.1\r\nHost: \(running.host)\r\nOrigin: \(running.origin)\r\nX-Torrentia-Request: 1\r\n\
            Content-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)
            """))
        #expect(login.status == 200)
        let setCookie = try #require(login.header("Set-Cookie"))
        #expect(setCookie.contains("HttpOnly") && setCookie.contains("SameSite=Strict"))
        let cookie = String(setCookie.split(separator: ";")[0])
        let csrf = try #require((try JSONSerialization.jsonObject(with: login.body) as? [String: Any])?["csrfToken"] as? String)

        let list = try #require(try await RawHTTP.request(port: running.port, """
            GET /api/torrents HTTP/1.1\r\nHost: \(running.host)\r\nCookie: \(cookie)\r\nX-Torrentia-Request: 1\r\n\r\n
            """))
        #expect(list.status == 200)
        #expect(list.header("Cache-Control") == "no-store")
        #expect(list.text.contains("Ubuntu 26.04 Desktop"))

        // Cross-site attempt riding the cookie: foreign Origin, no custom header value it could set.
        let command = #"{"ids":["\#(RemoteFixtures.idA.rawValue)"]}"#
        let forged = try #require(try await RawHTTP.request(port: running.port, """
            POST /api/torrents/pause HTTP/1.1\r\nHost: \(running.host)\r\nCookie: \(cookie)\r\nOrigin: http://evil.com\r\n\
            X-Torrentia-Request: 1\r\nX-CSRF-Token: \(csrf)\r\nContent-Type: application/json\r\nContent-Length: \(command.utf8.count)\r\n\r\n\(command)
            """))
        #expect(forged.status == 403)
        #expect(await running.dataSource.performed.isEmpty)

        let pause = try #require(try await RawHTTP.request(port: running.port, """
            POST /api/torrents/pause HTTP/1.1\r\nHost: \(running.host)\r\nCookie: \(cookie)\r\nOrigin: \(running.origin)\r\n\
            X-Torrentia-Request: 1\r\nX-CSRF-Token: \(csrf)\r\nContent-Type: application/json\r\nContent-Length: \(command.utf8.count)\r\n\r\n\(command)
            """))
        #expect(pause.status == 200)
        #expect(await running.dataSource.performed == [.pause([RemoteFixtures.idA])])

        let logout = try #require(try await RawHTTP.request(port: running.port, """
            POST /api/logout HTTP/1.1\r\nHost: \(running.host)\r\nCookie: \(cookie)\r\nOrigin: \(running.origin)\r\n\
            X-Torrentia-Request: 1\r\nX-CSRF-Token: \(csrf)\r\nContent-Length: 0\r\n\r\n
            """))
        #expect(logout.status == 200)

        let replay = try #require(try await RawHTTP.request(port: running.port, """
            GET /api/torrents HTTP/1.1\r\nHost: \(running.host)\r\nCookie: \(cookie)\r\nX-Torrentia-Request: 1\r\n\r\n
            """))
        #expect(replay.status == 401)
        #expect(!replay.text.contains("Ubuntu"))
    }

    @Test func oversizedAndChunkedRequestsAreRefused() async throws {
        let running = try await startServer()
        defer { Task { await running.server.stop() } }
        let big = try #require(try await RawHTTP.request(port: running.port, """
            POST /api/login HTTP/1.1\r\nHost: \(running.host)\r\nContent-Length: 5000000\r\n\r\n
            """))
        #expect(big.status == 413)
        let chunked = try #require(try await RawHTTP.request(port: running.port, """
            POST /api/login HTTP/1.1\r\nHost: \(running.host)\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n
            """))
        #expect(chunked.status == 501)
        let headerFlood = (0..<80).map { "X-Flood-\($0): \(String(repeating: "z", count: 300))" }.joined(separator: "\r\n")
        let flood = try #require(try await RawHTTP.request(port: running.port, "GET / HTTP/1.1\r\nHost: \(running.host)\r\n\(headerFlood)\r\n\r\n"))
        #expect(flood.status == 431)
        let longLine = try #require(try await RawHTTP.request(port: running.port,
                                                              "GET /\(String(repeating: "a", count: 10_000)) HTTP/1.1\r\n\r\n"))
        #expect(longLine.status == 414)
        #expect(await running.audit.contains(RemoteAuditEvent.Name.rejectedMalformed))
    }

    @Test func idleConnectionsAreClosed() async throws {
        let running = try await startServer(timeout: 1)
        defer { Task { await running.server.stop() } }
        let start = Date()
        // Half a request, then silence: the server must hang up on its own.
        let data = try await RawHTTP.exchange(port: running.port, bytes: Data("GET / HTTP/1.1\r\nHost: ".utf8), timeout: 10)
        #expect(data.isEmpty)
        #expect(Date().timeIntervalSince(start) < 8)
    }

    @Test func concurrentConnectionsAreCapped() async throws {
        let running = try await startServer(timeout: 6)
        defer { Task { await running.server.stop() } }
        var idle: [Int32] = []
        defer { idle.forEach { close($0) } }
        for _ in 0..<RemoteAccessServer.maximumConnections {
            idle.append(try RawHTTP.connectSocket(host: "127.0.0.1", port: running.port, timeout: 5))
        }
        try await Task.sleep(for: .milliseconds(500))
        let refused = try await RawHTTP.exchange(port: running.port,
                                                 bytes: Data("GET / HTTP/1.1\r\nHost: \(running.host)\r\n\r\n".utf8),
                                                 timeout: 5)
        #expect(refused.isEmpty)
        idle.forEach { close($0) }
        idle.removeAll()
        try await Task.sleep(for: .milliseconds(500))
        let accepted = try #require(try await RawHTTP.request(port: running.port, "GET / HTTP/1.1\r\nHost: \(running.host)\r\n\r\n"))
        #expect(accepted.status == 200)
    }

    // MARK: TLS

    @Test func servesOverTLSWithSecureCookies() async throws {
        let running = try await startServer(tls: true)
        defer { Task { await running.server.stop() } }
        #expect(running.status.usesTLS)
        #expect(running.status.urls.contains("https://127.0.0.1:\(running.port)"))

        let page = try #require(RawResponse.parse(try await TLSClient.exchange(
            port: running.port, text: "GET / HTTP/1.1\r\nHost: \(running.host)\r\n\r\n")))
        #expect(page.status == 200)

        let body = #"{"password":"\#(RemoteFixtures.password)"}"#
        let login = try #require(RawResponse.parse(try await TLSClient.exchange(port: running.port, text: """
            POST /api/login HTTP/1.1\r\nHost: \(running.host)\r\nOrigin: https://\(running.host)\r\nX-Torrentia-Request: 1\r\n\
            Content-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)
            """)))
        #expect(login.status == 200)
        #expect(login.header("Set-Cookie")?.contains("; Secure") == true)

        // Plain HTTP against the TLS port gets no HTTP answer.
        let plaintext = try? await RawHTTP.exchange(port: running.port,
                                                    bytes: Data("GET / HTTP/1.1\r\nHost: \(running.host)\r\n\r\n".utf8),
                                                    timeout: 5)
        #expect(plaintext.map { !String(decoding: $0, as: UTF8.self).contains("HTTP/1.1 200") } ?? true)
    }
}
