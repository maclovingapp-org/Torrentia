import Foundation
import Network
import Security
@testable import TorrentiaDomain
@testable import TorrentiaRemote

// MARK: - Fakes

actor MockRemoteDataSource: RemoteControlDataSource {
    var torrents: [TorrentSnapshot]
    var session = SessionSnapshot()
    var details: [TorrentID: RemoteTorrentDetail] = [:]
    private(set) var performed: [RemoteCommand] = []
    var failure: (any Error)?

    init(torrents: [TorrentSnapshot] = RemoteFixtures.torrents) {
        self.torrents = torrents
        var session = SessionSnapshot()
        session.downloadRate = 1_500_000
        session.uploadRate = 250_000
        // The remote reports payload only, like the app; totals include protocol overhead.
        session.payloadDownloadRate = 1_480_000
        session.payloadUploadRate = 240_000
        session.dhtNodes = 312
        self.session = session
        for torrent in torrents {
            details[torrent.id] = RemoteTorrentDetail(
                snapshot: torrent,
                files: [.init(name: "file.bin", size: torrent.wantedBytes, progress: torrent.progress)],
                trackers: [.init(url: "https://tracker.example.org/announce/0123456789abcdef0123456789?passkey=secret",
                                 status: "working")]
            )
        }
    }

    func remoteTorrents() async -> [TorrentSnapshot] { torrents }
    func remoteSession() async -> SessionSnapshot { session }
    func remoteDetail(_ id: TorrentID) async -> RemoteTorrentDetail? { details[id] }
    func remotePerform(_ command: RemoteCommand) async throws {
        if let failure { throw failure }
        performed.append(command)
    }

    func setFailure(_ error: (any Error)?) { failure = error }
}

actor RecordingAuditSink: RemoteAuditSink {
    private(set) var events: [RemoteAuditEvent] = []

    func record(_ event: RemoteAuditEvent) async {
        events.append(event)
    }

    func names() -> [String] { events.map(\.event) }

    func contains(_ name: String) -> Bool { events.contains { $0.event == name } }
}

enum RemoteFixtures {
    static let idA = TorrentID(String(repeating: "a", count: 40))!
    static let idB = TorrentID(String(repeating: "b", count: 40))!
    static let idC = TorrentID(String(repeating: "c", count: 64))!
    static let password = "correct-horse-battery-staple"
    static let magnet = "magnet:?xt=urn:btih:\(String(repeating: "d", count: 40))&dn=Example"

    static let torrents: [TorrentSnapshot] = [
        TorrentSnapshot(id: idA, infoHashes: InfoHashes(v1: idA.rawValue, v2: nil), name: "Ubuntu 26.04 Desktop",
                        activity: .downloading, progress: 0.42, wantedBytes: 6_000_000_000, wantedDoneBytes: 2_520_000_000,
                        downloadRate: 3_000_000, uploadRate: 100_000, connectedPeers: 12,
                        addedDate: Date(timeIntervalSince1970: 1_780_000_000),
                        savePath: "/Users/someone/Downloads/Linux"),
        TorrentSnapshot(id: idB, infoHashes: InfoHashes(v1: idB.rawValue, v2: nil), name: "Big Buck Bunny",
                        activity: .seeding, progress: 1, wantedBytes: 276_000_000, wantedDoneBytes: 276_000_000,
                        allTimeUploaded: 552_000_000, connectedPeers: 3,
                        addedDate: Date(timeIntervalSince1970: 1_770_000_000), savePath: "/Users/someone/Movies"),
        TorrentSnapshot(id: idC, infoHashes: InfoHashes(v1: nil, v2: idC.rawValue), name: "Paused dataset",
                        activity: .paused, errorMessage: "Disk full at /Users/someone/Data", progress: 0.1,
                        wantedBytes: 10_000, addedDate: Date(timeIntervalSince1970: 1_760_000_000), isPaused: true),
    ]
}

// MARK: - Pipeline harness

/// Drives `RemoteRequestHandler` directly: request struct in, response struct out.
struct PipelineHarness {
    static let port = 47821
    static let host = "localhost:47821"
    static let origin = "http://localhost:47821"

    let handler: RemoteRequestHandler
    let credentials: RemoteCredentialManager
    let storage: InMemoryRemoteSecretStorage
    let dataSource: MockRemoteDataSource
    let audit: RecordingAuditSink
    let now: Date

    static func make(configuration: RemoteAccessConfiguration = .enabledLoopback, usesTLS: Bool = false,
                     localAddresses: [String] = [], hostNames: [String] = [],
                     setPassword: Bool = true) async throws -> PipelineHarness {
        let storage = InMemoryRemoteSecretStorage()
        let credentials = RemoteCredentialManager(storage: storage)
        if setPassword { try await credentials.setPassword(RemoteFixtures.password) }
        let dataSource = MockRemoteDataSource()
        let audit = RecordingAuditSink()
        let policy = HostPolicy.make(configuration: configuration, port: port, usesTLS: usesTLS,
                                     localAddresses: localAddresses.compactMap(IPAddress.init), hostNames: hostNames)
        let handler = RemoteRequestHandler(configuration: configuration, hostPolicy: policy, credentials: credentials,
                                           dataSource: dataSource, audit: audit)
        return PipelineHarness(handler: handler, credentials: credentials, storage: storage, dataSource: dataSource,
                               audit: audit, now: Date(timeIntervalSince1970: 1_790_000_000))
    }

    /// Sends a request with browser-like defaults for a same-origin page. Pass a header
    /// value of nil in `headers` to remove a default.
    func send(_ method: String, _ target: String, body: String? = nil, headers: [String: String?] = [:],
              from address: String = "127.0.0.1", at date: Date? = nil) async -> HTTPResponse {
        var merged: [String: String?] = ["Host": Self.host]
        if target.hasPrefix("/api") { merged["X-Torrentia-Request"] = "1" }
        if method != "GET" {
            merged["Origin"] = Self.origin
            merged["Content-Type"] = "application/json"
        }
        for (key, value) in headers { merged[key] = value }
        let list = merged.compactMap { key, value in value.map { (name: key, value: $0) } }
            .sorted { $0.name < $1.name }
        let request = HTTPRequest(method: method, target: target, headers: list, body: Data((body ?? "").utf8))
        return await handler.handle(request, context: RemoteRequestContext(remoteAddress: IPAddress(address)!,
                                                                           now: date ?? now))
    }

    /// Signs in and returns the cookie header value and CSRF token.
    func login(from address: String = "127.0.0.1", at date: Date? = nil) async throws -> (cookie: String, csrf: String) {
        let response = await send("POST", "/api/login", body: #"{"password":"\#(RemoteFixtures.password)"}"#,
                                  from: address, at: date)
        guard response.status == 200, let setCookie = response.header("Set-Cookie"),
              let json = try JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let csrf = json["csrfToken"] as? String else {
            throw HarnessError.loginFailed(response.status)
        }
        let cookie = String(setCookie.split(separator: ";")[0])
        return (cookie, csrf)
    }

    func authed(_ method: String, _ target: String, body: String? = nil, session: (cookie: String, csrf: String),
                extra: [String: String?] = [:], from address: String = "127.0.0.1", at date: Date? = nil) async -> HTTPResponse {
        var headers: [String: String?] = ["Cookie": session.cookie]
        if method != "GET" { headers["X-CSRF-Token"] = session.csrf }
        for (key, value) in extra { headers[key] = value }
        return await send(method, target, body: body, headers: headers, from: address, at: date)
    }
}

enum HarnessError: Error { case loginFailed(Int), socket(String), tls(String) }

extension RemoteAccessConfiguration {
    static var enabledLoopback: RemoteAccessConfiguration {
        var configuration = RemoteAccessConfiguration()
        configuration.isEnabled = true
        return configuration
    }
}

extension HTTPResponse {
    var json: [String: Any]? { try? JSONSerialization.jsonObject(with: body) as? [String: Any] }
    var jsonArray: [[String: Any]]? { try? JSONSerialization.jsonObject(with: body) as? [[String: Any]] }
    var text: String { String(decoding: body, as: UTF8.self) }
}

// MARK: - Raw socket client

struct RawResponse {
    var status: Int
    var headers: [(String, String)]
    var body: Data
    var raw: Data

    func header(_ name: String) -> String? {
        headers.first { $0.0.lowercased() == name.lowercased() }?.1
    }

    var text: String { String(decoding: body, as: UTF8.self) }

    static func parse(_ data: Data) -> RawResponse? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<split.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let statusLine = lines.removeFirst().split(separator: " ")
        guard statusLine.count >= 2, let status = Int(statusLine[1]) else { return nil }
        let headers = lines.compactMap { line -> (String, String)? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        return RawResponse(status: status, headers: headers, body: Data(data[split.upperBound...]), raw: data)
    }
}

/// A deliberately dumb TCP client: writes exactly the bytes given and reads until the server
/// closes. This is what lets tests send headers no browser or URLSession would.
enum RawHTTP {
    static func exchange(host: String = "127.0.0.1", port: Int, bytes: Data, timeout: TimeInterval = 15) async throws -> Data {
        try await Task.detached {
            let fd = try connectSocket(host: host, port: port, timeout: timeout)
            defer { close(fd) }
            try writeAll(fd, bytes)
            return readAll(fd)
        }.value
    }

    static func request(port: Int, _ text: String) async throws -> RawResponse? {
        RawResponse.parse(try await exchange(port: port, bytes: Data(text.utf8)))
    }

    static func connectSocket(host: String, port: Int, timeout: TimeInterval) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HarnessError.socket("socket") }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        inet_pton(AF_INET, host, &address.sin_addr)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            throw HarnessError.socket("connect errno \(errno)")
        }
        return fd
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        var offset = 0
        let bytes = [UInt8](data)
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            // The server may legitimately close early (e.g. oversized body); stop writing then.
            if written <= 0 { return }
            offset += written
        }
    }

    static func readAll(_ fd: Int32) -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 { break }
            result.append(contentsOf: buffer[0..<count])
        }
        return result
    }
}

// MARK: - TLS client

/// Minimal TLS client on Network.framework that trusts any certificate (the test server
/// uses a throwaway self-signed one).
enum TLSClient {
    static func exchange(port: Int, text: String) async throws -> Data {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in complete(true) },
                                              DispatchQueue(label: "tests.tls.verify"))
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: parameters)
        let queue = DispatchQueue(label: "tests.tls.client")
        defer { connection.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = OnceGate()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.open() { continuation.resume() }
                case .failed(let error), .waiting(let error): if once.open() { continuation.resume(throwing: error) }
                default: break
                }
            }
            connection.start(queue: queue)
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in continuation.resume() })
        }
        var result = Data()
        while true {
            let (data, done) = await withCheckedContinuation { (continuation: CheckedContinuation<(Data?, Bool), Never>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                    continuation.resume(returning: (data, complete || error != nil))
                }
            }
            if let data { result.append(data) }
            if done { break }
        }
        return result
    }
}

final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    func open() -> Bool { lock.withLock { defer { opened = true }; return !opened } }
}

/// Creates a throwaway self-signed identity with /usr/bin/openssl, imported into memory only.
enum TestIdentity {
    static func make() throws -> SecIdentity {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("torrentia-remote-tls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = directory.appendingPathComponent("key.pem").path
        let cert = directory.appendingPathComponent("cert.pem").path
        let p12 = directory.appendingPathComponent("identity.p12").path
        try run(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "1",
                 "-subj", "/CN=localhost"])
        try run(["pkcs12", "-export", "-inkey", key, "-in", cert, "-out", p12, "-passout", "pass:test-pass"])
        let data = try Data(contentsOf: URL(fileURLWithPath: p12))
        let options: [String: Any] = [kSecImportExportPassphrase as String: "test-pass",
                                      kSecImportToMemoryOnly as String: true]
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let array = items as? [[String: Any]], let first = array.first,
              let identity = first[kSecImportItemIdentity as String] else {
            throw HarnessError.tls("SecPKCS12Import failed: \(status)")
        }
        return identity as! SecIdentity // swiftlint:disable:this force_cast
    }

    private static func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw HarnessError.tls("openssl \(arguments[0]) failed") }
    }
}
