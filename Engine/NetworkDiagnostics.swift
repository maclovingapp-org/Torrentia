import Foundation
import Network
import TorrentiaDomain

public struct NetworkInterfaceInfo: Sendable, Hashable, Identifiable {
    public var name: String
    public var addresses: [String]
    public var isUp: Bool
    public var id: String { name }

    /// Heuristic: tunnel-style interfaces commonly used by VPN clients.
    public var looksLikeVPN: Bool {
        ["utun", "ipsec", "ppp", "tun", "tap", "wg"].contains { name.hasPrefix($0) }
    }
    public var isLoopback: Bool { name.hasPrefix("lo") }
}

public enum NetworkDiagnostics {
    /// Lists interfaces with IP addresses (getifaddrs; no special permission needed).
    public static func interfaces() -> [NetworkInterfaceInfo] {
        var result: [String: NetworkInterfaceInfo] = [:]
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let name = String(cString: entry.pointee.ifa_name)
            let flags = Int32(entry.pointee.ifa_flags)
            var info = result[name] ?? NetworkInterfaceInfo(name: name, addresses: [], isUp: (flags & IFF_UP) != 0)
            if let addr = entry.pointee.ifa_addr, let text = numericHost(addr) {
                info.addresses.append(text)
            }
            result[name] = info
        }
        return result.values.filter { !$0.addresses.isEmpty }.sorted { $0.name < $1.name }
    }

    static func numericHost(_ addr: UnsafeMutablePointer<sockaddr>) -> String? {
        let family = Int32(addr.pointee.sa_family)
        guard family == AF_INET || family == AF_INET6 else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
        guard getnameinfo(addr, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public static func interfaceIsAvailable(_ name: String) -> Bool {
        interfaces().contains { $0.name == name && $0.isUp }
    }

    /// Non-loopback addresses of this Mac (for Remote Access certificates and Host checks).
    public static func localAddresses() -> [String] {
        interfaces().filter { !$0.isLoopback && $0.isUp }.flatMap(\.addresses).filter { !$0.hasPrefix("fe80") }
    }

    // MARK: Port test

    public struct PortTestResult: Sendable, Equatable {
        public enum Verdict: Sendable, Equatable {
            case likelyReachable, likelyUnreachable, unknown
        }
        public var port: Int
        public var listeningLocally: Bool
        public var routerMapping: ListenStatus.MappingState
        public var incomingConnectionsObserved: Bool
        /// nil when the test couldn't be attempted (no external address known).
        public var loopbackThroughRouter: Bool?
        public var externalAddress: String?
        public var verdict: Verdict
        public var explanation: String
    }

    /// Tests what can be tested locally, without contacting any third-party service:
    /// 1. the listening socket accepts connections on this Mac;
    /// 2. router port mapping (UPnP / NAT-PMP) status;
    /// 3. whether peers have connected in since launch (the best real-world signal);
    /// 4. a connection to our own public address, which only works if the router supports
    ///    NAT loopback — so a failure here is not conclusive.
    public static func testPort(_ listen: ListenStatus, incomingObserved: Bool) async -> PortTestResult {
        let port = listen.listenPort
        let local = port > 0 ? await canConnect(host: "127.0.0.1", port: port, timeout: 2) : false
        var hairpin: Bool?
        if let external = listen.externalAddress, port > 0 {
            let mappedPort: Int
            switch (listen.upnp, listen.natpmp) {
            case (.mapped(let p, _), _), (_, .mapped(let p, _)): mappedPort = p
            default: mappedPort = port
            }
            hairpin = await canConnect(host: external, port: mappedPort, timeout: 3)
        }
        let mapping: ListenStatus.MappingState
        switch (listen.upnp, listen.natpmp) {
        case (.mapped, _): mapping = listen.upnp
        case (_, .mapped): mapping = listen.natpmp
        case (.failed, _): mapping = listen.upnp
        case (_, .failed): mapping = listen.natpmp
        case (.pending, _), (_, .pending): mapping = .pending
        default: mapping = .disabled
        }

        let verdict: PortTestResult.Verdict
        let explanation: String
        if !local {
            verdict = .likelyUnreachable
            explanation = String(localized: "Torrentia isn’t accepting connections on port \(port) on this Mac. Another app may be using it; try a different port.")
        } else if incomingObserved {
            verdict = .likelyReachable
            explanation = String(localized: "Peers have connected to Torrentia from outside, so your port is reachable right now.")
        } else if hairpin == true {
            verdict = .likelyReachable
            explanation = String(localized: "A connection through your public address reached Torrentia. Peers can most likely connect in.")
        } else if case .mapped = mapping {
            verdict = .unknown
            explanation = String(localized: "Your router mapped the port, but no peer has connected in yet. If your provider uses carrier-grade NAT, incoming connections may still be blocked.")
        } else {
            verdict = .unknown
            explanation = String(localized: "Torrentia is listening, but it can’t confirm that peers on the internet can reach it. Downloads still work using outgoing connections.")
        }
        return PortTestResult(port: port, listeningLocally: local, routerMapping: mapping,
                              incomingConnectionsObserved: incomingObserved, loopbackThroughRouter: hairpin,
                              externalAddress: listen.externalAddress, verdict: verdict, explanation: explanation)
    }

    public static func canConnect(host: String, port: Int, timeout: TimeInterval) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let resolver = OneShot()
        return await withCheckedContinuation { continuation in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resolver.fire() { continuation.resume(returning: true) }
                    connection.cancel()
                case .failed, .cancelled:
                    if resolver.fire() { continuation.resume(returning: false) }
                case .waiting:
                    if resolver.fire() { continuation.resume(returning: false) }
                    connection.cancel()
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if resolver.fire() { continuation.resume(returning: false) }
                connection.cancel()
            }
        }
    }

    final class OneShot: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func fire() -> Bool { lock.withLock { if fired { return false }; fired = true; return true } }
    }
}
