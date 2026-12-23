import Foundation

/// User-facing settings for the web remote. The defaults are the safe ones: the server is
/// off, and when switched on it only listens on the loopback interface.
public struct RemoteAccessConfiguration: Sendable, Codable, Hashable {
    /// Master switch. Disabled by default.
    public var isEnabled: Bool = false
    /// TCP port. 0 asks the system for an ephemeral port (used by tests).
    public var port: Int = 47821
    /// Accept connections from other devices. Requires a TLS identity.
    public var allowLAN: Bool = false
    /// CIDR allowlist for non-loopback clients. Empty means private and link-local ranges
    /// (RFC 1918, 169.254/16, fc00::/7, fe80::/10); carrier-grade NAT is never implied.
    public var allowedNetworks: [String] = []
    public var sessionLifetimeMinutes: Int = 480
    /// Extra `Host` header values accepted when LAN access is on (e.g. "mymac.local").
    public var additionalHostnames: [String] = []
    /// Answer Transmission's remote-control protocol on /transmission/rpc.
    public var transmissionRPCEnabled: Bool = false
    /// The user name Transmission apps sign in with (the password is the Remote Access one).
    public var transmissionUsername: String = "torrentia"
    /// Also serve the Transmission protocol over plain HTTP, for apps that can't accept the
    /// self-signed certificate. Off by default; the browser remote is never served this way.
    public var plainHTTPForTransmission: Bool = false
    public var plainHTTPPort: Int = 9091
    /// Announce the remote with Bonjour while local-network access is on.
    public var advertiseOnNetwork: Bool = true

    public static let sessionLifetimeRange = 5...10_080
    public static let portRange = 1024...65_535

    public init() {}

    /// Human-readable problems that prevent the server from starting. Empty when valid.
    public func validationProblems() -> [String] {
        var problems: [String] = []
        if port != 0, !Self.portRange.contains(port) {
            problems.append("The port must be between \(Self.portRange.lowerBound) and \(Self.portRange.upperBound).")
        }
        if !Self.sessionLifetimeRange.contains(sessionLifetimeMinutes) {
            problems.append("Session lifetime must be between 5 minutes and 7 days.")
        }
        for entry in allowedNetworks {
            guard let network = IPNetwork(entry) else {
                problems.append("“\(entry.prefix(64))” is not a valid network (use CIDR notation such as 192.168.1.0/24).")
                continue
            }
            if network.isTooBroad {
                problems.append("“\(entry.prefix(64))” is too broad; list only your local networks.")
            }
        }
        if transmissionRPCEnabled {
            let user = transmissionUsername.trimmingCharacters(in: .whitespaces)
            if user.isEmpty || user.contains(":") || user.count > 64 {
                problems.append("The Transmission user name must be 1 to 64 characters without a colon.")
            }
            if plainHTTPForTransmission {
                if !Self.portRange.contains(plainHTTPPort) {
                    problems.append("The plain HTTP port must be between \(Self.portRange.lowerBound) and \(Self.portRange.upperBound).")
                } else if plainHTTPPort == port {
                    problems.append("The plain HTTP port must differ from the Remote Access port.")
                }
            }
        }
        for name in additionalHostnames where !Self.isAcceptableHostname(name) {
            problems.append("“\(name.prefix(64))” is not a valid host name.")
        }
        return problems
    }

    static func isAcceptableHostname(_ name: String) -> Bool {
        if IPAddress(name) != nil { return true }
        guard !name.isEmpty, name.utf8.count <= 253, !name.hasPrefix("."), !name.hasSuffix("."),
              !name.hasPrefix("-") else { return false }
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.")
        guard name.allSatisfy(allowed.contains) else { return false }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0.count <= 63 }
    }

    // Decoding tolerates missing keys so settings written by older builds keep working.
    private enum CodingKeys: String, CodingKey {
        case isEnabled, port, allowLAN, allowedNetworks, sessionLifetimeMinutes, additionalHostnames
        case transmissionRPCEnabled, transmissionUsername, plainHTTPForTransmission, plainHTTPPort, advertiseOnNetwork
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = RemoteAccessConfiguration()
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? defaults.isEnabled
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? defaults.port
        allowLAN = try container.decodeIfPresent(Bool.self, forKey: .allowLAN) ?? defaults.allowLAN
        allowedNetworks = try container.decodeIfPresent([String].self, forKey: .allowedNetworks) ?? []
        sessionLifetimeMinutes = try container.decodeIfPresent(Int.self, forKey: .sessionLifetimeMinutes)
            ?? defaults.sessionLifetimeMinutes
        additionalHostnames = try container.decodeIfPresent([String].self, forKey: .additionalHostnames) ?? []
        transmissionRPCEnabled = try container.decodeIfPresent(Bool.self, forKey: .transmissionRPCEnabled) ?? false
        transmissionUsername = try container.decodeIfPresent(String.self, forKey: .transmissionUsername) ?? defaults.transmissionUsername
        plainHTTPForTransmission = try container.decodeIfPresent(Bool.self, forKey: .plainHTTPForTransmission) ?? false
        plainHTTPPort = try container.decodeIfPresent(Int.self, forKey: .plainHTTPPort) ?? defaults.plainHTTPPort
        advertiseOnNetwork = try container.decodeIfPresent(Bool.self, forKey: .advertiseOnNetwork) ?? true
    }
}
