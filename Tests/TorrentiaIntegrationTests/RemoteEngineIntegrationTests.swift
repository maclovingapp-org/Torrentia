import Foundation
import Network
import Testing
@testable import TorrentiaEngine
import TorrentiaDomain
import TorrentiaRemote

/// Remote Access end to end: the real server on loopback, backed by a real engine, spoken to
/// over raw HTTP. Complements the unit-level security tests in TorrentiaTests/Remote.
@Suite("Remote API with the real engine", .serialized)
struct RemoteEngineIntegrationTests {

    struct EngineSource: RemoteControlDataSource {
        let engine: TorrentEngine
        let savePath: String
        func remoteTorrents() async -> [TorrentSnapshot] { await engine.allSnapshots() }
        func remoteSession() async -> SessionSnapshot { SessionSnapshot() }
        func remoteDetail(_ id: TorrentID) async -> RemoteTorrentDetail? {
            guard let s = await engine.snapshot(id) else { return nil }
            return RemoteTorrentDetail(snapshot: s, fileStatuses: await engine.files(id) ?? [], trackerStatuses: await engine.trackers(id) ?? [])
        }
        func remotePerform(_ command: RemoteCommand) async throws {
            switch command {
            case .start(let ids): await engine.resume(ids)
            case .pause(let ids): await engine.pause(ids)
            case .remove(let ids, _): await engine.remove(ids)
            case .addMagnet(let m): _ = try await engine.add(.magnet(m), options: AddTorrentOptions(savePath: savePath))
            case .addTorrentFile(let d): _ = try await engine.add(.torrentFile(d), options: AddTorrentOptions(savePath: savePath))
            case .addTorrentURL: break
            }
        }
    }

    actor AuditCollector: RemoteAuditSink {
        var events: [RemoteAuditEvent] = []
        func record(_ event: RemoteAuditEvent) async { events.append(event) }
    }

    /// Sends raw bytes and returns the full HTTP response text.
    static func raw(_ port: Int, _ request: String) async throws -> String {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        return try await withCheckedThrowingContinuation { continuation in
            let box = ResultBox()
            connection.stateUpdateHandler = { state in
                if case .ready = state {
                    connection.send(content: Data(request.utf8), completion: .contentProcessed { _ in })
                    @Sendable func read(_ acc: Data) {
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, complete, error in
                            var acc = acc
                            if let data { acc.append(data) }
                            if complete || error != nil {
                                if box.fire() { continuation.resume(returning: String(decoding: acc, as: UTF8.self)) }
                                connection.cancel()
                            } else { read(acc) }
                        }
                    }
                    read(Data())
                } else if case .failed(let error) = state {
                    if box.fire() { continuation.resume(throwing: error) }
                }
            }
            connection.start(queue: .global())
        }
    }

    final class ResultBox: @unchecked Sendable {
        private let lock = NSLock(); private var done = false
        func fire() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    static func request(_ method: String, _ path: String, port: Int, cookie: String? = nil, csrf: String? = nil,
                        origin: Bool = true, body: String? = nil) -> String {
        var lines = ["\(method) \(path) HTTP/1.1", "Host: 127.0.0.1:\(port)", "X-Torrentia-Request: 1", "Connection: close"]
        if origin { lines.append("Origin: http://127.0.0.1:\(port)") }
        if let cookie { lines.append("Cookie: torrentia_session=\(cookie)") }
        if let csrf { lines.append("X-CSRF-Token: \(csrf)") }
        if let body { lines.append("Content-Type: application/json"); lines.append("Content-Length: \(body.utf8.count)") }
        return lines.joined(separator: "\r\n") + "\r\n\r\n" + (body ?? "")
    }

    @Test("Sign in, list, pause and resume real torrents; unauthenticated and forged requests are refused")
    func authenticatedControl() async throws {
        let harness = EngineHarness(name: "remote")
        defer { harness.cleanUp() }
        try await harness.start()
        let (created, dir) = try await EngineLifecycleTests.sampleTorrent("remote-fixture")
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = try await harness.engine.add(.torrentFile(created.torrentData), options: AddTorrentOptions(savePath: harness.downloads.path))

        let credentials = RemoteCredentialManager(storage: InMemoryRemoteSecretStorage())
        let password = try await credentials.generatePassword()
        var configuration = RemoteAccessConfiguration()
        configuration.isEnabled = true
        configuration.port = 0
        let audit = AuditCollector()
        let server = RemoteAccessServer(configuration: configuration, credentials: credentials,
                                        dataSource: EngineSource(engine: harness.engine, savePath: harness.downloads.path),
                                        audit: audit, tlsIdentity: nil)
        let status = try await server.start()
        let port = status.boundPort
        #expect(status.isRunning && port > 0)

        // Unauthenticated access is refused.
        let anonymous = try await Self.raw(port, Self.request("GET", "/api/torrents", port: port))
        #expect(anonymous.hasPrefix("HTTP/1.1 401"))

        // Wrong password is refused and audited.
        let bad = try await Self.raw(port, Self.request("POST", "/api/login", port: port, body: #"{"password":"not-the-password"}"#))
        #expect(bad.hasPrefix("HTTP/1.1 401") || bad.hasPrefix("HTTP/1.1 403"))

        // Correct password yields a session cookie and CSRF token.
        let login = try await Self.raw(port, Self.request("POST", "/api/login", port: port, body: "{\"password\":\"\(password)\"}"))
        #expect(login.hasPrefix("HTTP/1.1 200"))
        let cookie = try #require(login.range(of: #"torrentia_session=([^;\r\n]+)"#, options: .regularExpression)
            .map { String(login[$0].dropFirst("torrentia_session=".count)) })
        let csrf = try #require(login.range(of: #""csrfToken"\s*:\s*"([^"]+)""#, options: .regularExpression)
            .map { String(login[$0]).components(separatedBy: "\"").dropLast().last ?? "" })

        // The torrent list comes from the real engine.
        let list = try await Self.raw(port, Self.request("GET", "/api/torrents", port: port, cookie: cookie))
        #expect(list.hasPrefix("HTTP/1.1 200"))
        #expect(list.contains(id.rawValue))

        // State-changing request without CSRF token is refused; with it, the engine obeys.
        let forged = try await Self.raw(port, Self.request("POST", "/api/torrents/pause", port: port, cookie: cookie, body: "{\"ids\":[\"\(id.rawValue)\"]}"))
        #expect(forged.hasPrefix("HTTP/1.1 403"))
        let paused = try await Self.raw(port, Self.request("POST", "/api/torrents/pause", port: port, cookie: cookie, csrf: csrf, body: "{\"ids\":[\"\(id.rawValue)\"]}"))
        #expect(paused.hasPrefix("HTTP/1.1 2"))
        let snapshot = await harness.waitUntil(id, timeout: 10) { $0.isPaused }
        #expect(snapshot?.isPaused == true)

        // A cross-site Origin is refused even with valid credentials.
        var crossSite = Self.request("POST", "/api/torrents/start", port: port, cookie: cookie, csrf: csrf, origin: false, body: "{\"ids\":[\"\(id.rawValue)\"]}")
        crossSite = crossSite.replacingOccurrences(of: "Connection: close", with: "Connection: close\r\nOrigin: https://evil.example")
        let cross = try await Self.raw(port, crossSite)
        #expect(cross.hasPrefix("HTTP/1.1 403"))

        // Logging out revokes the token (replay refused).
        _ = try await Self.raw(port, Self.request("POST", "/api/logout", port: port, cookie: cookie, csrf: csrf, body: "{}"))
        let replay = try await Self.raw(port, Self.request("GET", "/api/torrents", port: port, cookie: cookie))
        #expect(replay.hasPrefix("HTTP/1.1 401"))

        let events = await audit.events.map(\.event)
        #expect(events.contains("login.success"))
        #expect(events.contains("login.failure"))
        await server.stop()
        await harness.stop()
    }
}
