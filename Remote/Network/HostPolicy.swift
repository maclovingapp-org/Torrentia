import Foundation

/// The set of `Host` header values the server answers to. Checking it defeats DNS
/// rebinding: a hostile page that re-points its own domain at 127.0.0.1 still sends its
/// own domain in `Host`, so the request is refused before any cookie matters.
struct HostPolicy: Sendable, Equatable {
    let port: Int
    let usesTLS: Bool
    /// Lowercased host names and address literals, without port.
    let names: Set<String>

    init(port: Int, usesTLS: Bool, names: some Sequence<String>) {
        self.port = port
        self.usesTLS = usesTLS
        self.names = Set(names.map { $0.lowercased() })
    }

    static let loopbackNames = ["localhost", "127.0.0.1", "[::1]"]

    /// Builds the policy for a configuration. LAN mode adds this Mac's addresses and names.
    static func make(configuration: RemoteAccessConfiguration, port: Int, usesTLS: Bool,
                     localAddresses: [IPAddress] = LocalInterfaces.addresses(),
                     hostNames: [String] = LocalInterfaces.hostNames()) -> HostPolicy {
        var names = loopbackNames
        if configuration.allowLAN {
            names += localAddresses.filter { !$0.isLoopback }.map(\.hostLiteral)
            names += hostNames
            names += configuration.additionalHostnames.map { name in
                IPAddress(name).map(\.hostLiteral) ?? name
            }
        }
        return HostPolicy(port: port, usesTLS: usesTLS, names: names)
    }

    var scheme: String { usesTLS ? "https" : "http" }
    private var defaultPort: Int { usesTLS ? 443 : 80 }

    /// Validates a raw `Host` header value such as "localhost:47821" or "[::1]:47821".
    func allows(_ hostHeader: String?) -> Bool {
        guard let authority = Self.split(hostHeader) else { return false }
        guard names.contains(authority.host) else { return false }
        if let explicit = authority.port { return explicit == port }
        return port == defaultPort
    }

    /// The origin a same-site browser request must carry, derived from the validated Host.
    func expectedOrigin(for hostHeader: String) -> String? {
        guard allows(hostHeader), let authority = Self.split(hostHeader) else { return nil }
        let portPart = authority.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(authority.host)\(portPart)"
    }

    /// Splits "host[:port]" strictly: no user info, no path, numeric port only.
    static func split(_ value: String?) -> (host: String, port: Int?)? {
        guard let value, !value.isEmpty, value.utf8.count <= 300 else { return nil }
        let lowered = value.lowercased()
        guard !lowered.contains(where: { $0 == "@" || $0 == "/" || $0 == "\\" || $0 == " " || $0 == "?" || $0 == "#" })
        else { return nil }
        let host: String
        var portText: Substring?
        if lowered.hasPrefix("[") {
            guard let close = lowered.firstIndex(of: "]") else { return nil }
            host = String(lowered[...close])
            let rest = lowered[lowered.index(after: close)...]
            if !rest.isEmpty {
                guard rest.first == ":" else { return nil }
                portText = rest.dropFirst()
            }
        } else {
            let parts = lowered.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return nil }
            host = String(parts[0])
            if parts.count == 2 { portText = parts[1] }
        }
        guard !host.isEmpty else { return nil }
        if let portText {
            guard !portText.isEmpty, portText.count <= 5, portText.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let port = Int(portText), (1...65_535).contains(port) else { return nil }
            return (host, port)
        }
        return (host, nil)
    }
}

/// This Mac's own addresses and names, for LAN-mode Host validation and display.
enum LocalInterfaces {
    static func addresses() -> [IPAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [IPAddress] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, let socketAddress = entry.pointee.ifa_addr else { continue }
            switch Int32(socketAddress.pointee.sa_family) {
            case AF_INET:
                let bytes = socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
                }
                if let address = IPAddress(bytes: bytes) { result.append(address) }
            case AF_INET6:
                let bytes = socketAddress.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
                }
                // Link-local IPv6 needs a zone identifier in URLs, which browsers handle
                // inconsistently; leave it out rather than advertise an address that fails.
                if let address = IPAddress(bytes: bytes), !(bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) {
                    result.append(address)
                }
            default:
                continue
            }
        }
        var seen = Set<IPAddress>()
        return result.filter { seen.insert($0).inserted }
    }

    static func hostNames() -> [String] {
        var names: [String] = []
        let processName = ProcessInfo.processInfo.hostName
        if !processName.isEmpty { names.append(processName) }
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count) == 0 {
            let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if !name.isEmpty { names.append(name) }
        }
        // Bonjour name: "<LocalHostName>.local".
        for name in names where !name.hasSuffix(".local") {
            let short = name.split(separator: ".").first.map(String.init) ?? name
            names.append("\(short).local")
        }
        return Array(Set(names.map { $0.lowercased() }.filter(RemoteAccessConfiguration.isAcceptableHostname)))
            .sorted()
    }
}
