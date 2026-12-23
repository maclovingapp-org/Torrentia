import Foundation
import Network
import Security

/// The web remote's listener. It never maps ports on the router (no UPnP / NAT-PMP) and has
/// no WAN mode: it listens on 127.0.0.1 unless LAN access is explicitly enabled, and LAN
/// access requires TLS.
///
/// Transport only: framing, limits and timeouts live here; every decision about a request
/// is made by `RemoteRequestHandler`.
public actor RemoteAccessServer {
    public static let maximumConnections = 32
    public static let requestTimeout: TimeInterval = 10

    private let configuration: RemoteAccessConfiguration
    private let credentials: RemoteCredentialManager
    private let dataSource: RemoteControlDataSource
    private let auditSink: RemoteAuditSink
    private let tlsIdentity: SecIdentity?
    /// Serves only Transmission's protocol (the plain-HTTP listener for Transmission apps).
    private let transmissionOnly: Bool
    private let transmission: TransmissionRPC?
    private let queue = DispatchQueue(label: "com.macloving.torrentia.remote.server")

    private var listener: NWListener?
    private var handler: RemoteRequestHandler?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var currentStatus = RemoteServerStatus.stopped
    private var hostPolicyRefreshed = Date.distantPast
    private var timeout = RemoteAccessServer.requestTimeout

    public init(configuration: RemoteAccessConfiguration, credentials: RemoteCredentialManager,
                dataSource: RemoteControlDataSource, audit: RemoteAuditSink, tlsIdentity: SecIdentity?,
                transmissionOnly: Bool = false, sharing other: RemoteAccessServer? = nil) {
        self.transmissionOnly = transmissionOnly
        var configuration = configuration
        if transmissionOnly { configuration.port = configuration.plainHTTPPort }
        self.configuration = configuration
        self.credentials = credentials
        self.dataSource = dataSource
        auditSink = audit
        self.tlsIdentity = transmissionOnly ? nil : tlsIdentity
        transmission = other?.transmission ?? (configuration.transmissionRPCEnabled
            ? TransmissionRPC(credentials: credentials, dataSource: dataSource, username: configuration.transmissionUsername) : nil)
    }

    public func status() -> RemoteServerStatus {
        currentStatus
    }

    /// Starts listening. Returns immediately with the current status if already running.
    ///
    /// TLS is used whenever an identity was supplied, including loopback-only mode.
    public func start() async throws -> RemoteServerStatus {
        if listener != nil { return currentStatus }
        guard configuration.isEnabled else { throw RemoteServerError.disabled }
        let problems = configuration.validationProblems()
        guard problems.isEmpty else { throw RemoteServerError.invalidConfiguration(problems) }
        guard !configuration.allowLAN || tlsIdentity != nil || transmissionOnly else { throw RemoteServerError.tlsRequiredForLAN }

        let newListener: NWListener
        do {
            newListener = try makeListener()
        } catch let error as RemoteServerError {
            currentStatus.lastError = error.localizedDescription
            throw error
        } catch {
            let failure = RemoteServerError.bindFailed(error.localizedDescription)
            currentStatus.lastError = failure.localizedDescription
            throw failure
        }

        let port: Int
        do {
            port = try await Self.waitUntilReady(newListener, queue: queue)
        } catch {
            newListener.cancel()
            let failure = RemoteServerError.bindFailed(String(describing: error))
            currentStatus = RemoteServerStatus(lastError: failure.localizedDescription)
            throw failure
        }

        await credentials.setSessionLifetime(minutes: configuration.sessionLifetimeMinutes)
        let usesTLS = tlsIdentity != nil
        let policy = HostPolicy.make(configuration: configuration, port: port, usesTLS: usesTLS)
        hostPolicyRefreshed = Date()
        let requestHandler = RemoteRequestHandler(configuration: configuration, hostPolicy: policy,
                                                  credentials: credentials, dataSource: dataSource, audit: auditSink,
                                                  transmissionOnly: transmissionOnly, transmission: transmission)
        handler = requestHandler
        listener = newListener

        newListener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let error), .waiting(let error):
                Task { await self?.listenerFailed(String(describing: error)) }
            default:
                break
            }
        }
        newListener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection) }
        }

        currentStatus = RemoteServerStatus(isRunning: true, boundPort: port, urls: Self.urls(for: policy, lan: configuration.allowLAN),
                                           usesTLS: usesTLS, allowsLAN: configuration.allowLAN, lastError: nil)
        await auditSink.record(RemoteAuditEvent(date: Date(), event: RemoteAuditEvent.Name.serverStarted,
                                                remoteAddress: "local", detail: transmissionOnly
                                                    ? "Transmission protocol over plain HTTP on \(configuration.allowLAN ? "the local network" : "127.0.0.1"), port \(port)"
                                                    : configuration.allowLAN
                                                    ? "Listening on the local network, port \(port), TLS"
                                                    : "Listening on 127.0.0.1, port \(port)\(usesTLS ? ", TLS" : "")",
                                                succeeded: true))
        return currentStatus
    }

    public func stop() async {
        guard let listener else { return }
        listener.newConnectionHandler = nil
        listener.stateUpdateHandler = nil
        listener.cancel()
        self.listener = nil
        handler = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        currentStatus = .stopped
        await auditSink.record(RemoteAuditEvent(date: Date(), event: RemoteAuditEvent.Name.serverStopped,
                                                remoteAddress: "local", detail: "Stopped", succeeded: true))
    }

    /// Test hook: shortens the per-connection deadline.
    func setRequestTimeout(_ seconds: TimeInterval) {
        timeout = seconds
    }

    // MARK: Listener

    private func makeListener() throws -> NWListener {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: configuration.port)) else {
            throw RemoteServerError.invalidConfiguration(["Invalid port."])
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters: NWParameters
        if let tlsIdentity {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            guard let identity = sec_identity_create(tlsIdentity) else {
                throw RemoteServerError.bindFailed("The TLS identity couldn’t be used.")
            }
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
            parameters = NWParameters(tls: tls, tcp: tcp)
        } else {
            parameters = NWParameters(tls: nil, tcp: tcp)
        }
        parameters.includePeerToPeer = false
        if configuration.allowLAN {
            let listener = try NWListener(using: parameters, on: port)
            if configuration.advertiseOnNetwork && !transmissionOnly {
                // "Torrentia on <Mac name>", found by Bonjour browsers and some remote apps.
                let txt = NWTXTRecord(["path": "/", "app": "Torrentia"])
                listener.service = NWListener.Service(name: Self.serviceName, type: "_https._tcp", txtRecord: txt)
            }
            return listener
        }
        // Bind the socket to 127.0.0.1 itself (verified with lsof: "TCP 127.0.0.1:port"),
        // rather than filtering by interface on a wildcard socket, which still binds *:port.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.acceptLocalOnly = true
        return try NWListener(using: parameters)
    }

    static var serviceName: String {
        let host = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        return String("Torrentia on \(host)".prefix(63))
    }

    private static func waitUntilReady(_ listener: NWListener, queue: DispatchQueue) async throws -> Int {
        let once = ResumeOnce()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let port = Int(listener.port?.rawValue ?? 0)
                    if once.claim() { continuation.resume(returning: port) }
                case .failed(let error), .waiting(let error):
                    if once.claim() { continuation.resume(throwing: error) }
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { $0.cancel() }
            listener.start(queue: queue)
        }
    }

    private func listenerFailed(_ reason: String) {
        guard listener != nil else { return }
        listener?.cancel()
        listener = nil
        handler = nil
        currentStatus = RemoteServerStatus(lastError: RemoteServerError.bindFailed(reason).localizedDescription)
    }

    static func urls(for policy: HostPolicy, lan: Bool) -> [String] {
        var hosts = ["127.0.0.1", "localhost"]
        if lan {
            hosts += policy.names
                .filter { !HostPolicy.loopbackNames.contains($0) }
                .sorted { lhs, rhs in
                    // Bonjour names first, then IPv4, then IPv6: the order a person would try them.
                    func rank(_ name: String) -> Int { name.hasSuffix(".local") ? 0 : name.hasPrefix("[") ? 2 : 1 }
                    return (rank(lhs), lhs) < (rank(rhs), rhs)
                }
        }
        return hosts.map { "\(policy.scheme)://\($0):\(policy.port)" }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) async {
        guard let handler else {
            connection.cancel()
            return
        }
        guard connections.count < Self.maximumConnections else {
            connection.cancel()
            return
        }
        if configuration.allowLAN, Date().timeIntervalSince(hostPolicyRefreshed) > 30 {
            // Addresses change with DHCP renewals and network switches.
            let current = await handler.hostPolicy
            await handler.updateHostPolicy(HostPolicy.make(configuration: configuration, port: current.port,
                                                           usesTLS: current.usesTLS))
            hostPolicyRefreshed = Date()
            currentStatus.urls = Self.urls(for: await handler.hostPolicy, lan: true)
        }
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        let queue = queue
        let timeout = timeout
        Task {
            await Self.serve(connection, handler: handler, queue: queue, timeout: timeout)
            self.connectionFinished(key)
        }
    }

    private func connectionFinished(_ key: ObjectIdentifier) {
        connections.removeValue(forKey: key)
    }

    /// Reads one request, answers it, and closes the connection.
    private static func serve(_ connection: NWConnection, handler: RemoteRequestHandler, queue: DispatchQueue,
                              timeout: TimeInterval) async {
        guard case .hostPort(let host, _) = connection.endpoint, let address = IPAddress(host),
              await handler.admitConnection(from: address) else {
            connection.cancel()
            return
        }

        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .waiting: connection.cancel()
            default: break
            }
        }
        connection.start(queue: queue)
        // One deadline for the whole request, TLS handshake included: slow-loris clients
        // lose their slot after `timeout` seconds no matter how they trickle bytes.
        let deadline = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + timeout, execute: deadline)

        var parser = HTTPRequestParser()
        while true {
            let chunk = await receive(on: connection)
            if chunk.failed {
                deadline.cancel()
                connection.cancel()
                return
            }
            if let data = chunk.data, !data.isEmpty {
                let context = RemoteRequestContext(remoteAddress: address, now: Date())
                let response: HTTPResponse
                switch parser.append(data) {
                case .needMoreData:
                    if chunk.isComplete { break }
                    continue
                case .complete(let request):
                    deadline.cancel()
                    response = await handler.handle(request, context: context)
                    await send(response, on: connection, queue: queue)
                    return
                case .failure(let status, let message):
                    deadline.cancel()
                    response = await handler.malformed(status: status, message: message, context: context)
                    await send(response, on: connection, queue: queue)
                    return
                }
            }
            if chunk.isComplete {
                deadline.cancel()
                connection.cancel()
                return
            }
        }
    }

    private struct Chunk: Sendable {
        var data: Data?
        var isComplete: Bool
        var failed: Bool
    }

    private static func receive(on connection: NWConnection) async -> Chunk {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                continuation.resume(returning: Chunk(data: data, isComplete: isComplete, failed: error != nil))
            }
        }
    }

    private static func send(_ response: HTTPResponse, on connection: NWConnection, queue: DispatchQueue) async {
        guard !response.dropConnection else {
            connection.cancel()
            return
        }
        let writeDeadline = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + requestTimeout, execute: writeDeadline)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(content: response.serialized(), contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in continuation.resume() })
        }
        writeDeadline.cancel()
        connection.cancel()
    }
}

/// Guards a continuation against double resumption from repeated state callbacks.
final class ResumeOnce: @unchecked Sendable {
    // `claimed` is only touched under `lock`.
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}
