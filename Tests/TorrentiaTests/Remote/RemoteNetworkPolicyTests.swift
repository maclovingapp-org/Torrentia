import Foundation
import Testing
@testable import TorrentiaRemote

@Suite("Remote configuration and network policy")
struct RemoteNetworkPolicyTests {

    // MARK: Configuration

    @Test func defaultsAreSafe() {
        let configuration = RemoteAccessConfiguration()
        #expect(configuration.isEnabled == false)
        #expect(configuration.allowLAN == false)
        #expect(configuration.port == 47821)
        #expect(configuration.allowedNetworks.isEmpty)
        #expect(configuration.sessionLifetimeMinutes == 480)
        #expect(configuration.validationProblems().isEmpty)
    }

    @Test func validationFindsProblems() {
        var configuration = RemoteAccessConfiguration()
        configuration.port = 80
        configuration.sessionLifetimeMinutes = 1
        configuration.allowedNetworks = ["192.168.1.0/24", "not-a-network", "10.0.0.0/33", "0.0.0.0/0", "::/0", "2000::/4"]
        configuration.additionalHostnames = ["mymac.local", "evil.com/path", "*.example.com", ""]
        let problems = configuration.validationProblems()
        #expect(problems.count == 10)
        configuration = RemoteAccessConfiguration()
        configuration.port = 0
        configuration.additionalHostnames = ["mymac.local", "192.168.1.20", "fd00::1"]
        configuration.allowedNetworks = ["192.168.1.0/24", "fd00::/8", "fc00::/7", "fe80::/10", "10.1.2.3"]
        #expect(configuration.validationProblems().isEmpty)
    }

    @Test func codableRoundTripAndTolerantDecoding() throws {
        var configuration = RemoteAccessConfiguration()
        configuration.isEnabled = true
        configuration.allowedNetworks = ["10.0.0.0/8"]
        let data = try JSONEncoder().encode(configuration)
        #expect(try JSONDecoder().decode(RemoteAccessConfiguration.self, from: data) == configuration)
        let partial = try JSONDecoder().decode(RemoteAccessConfiguration.self, from: Data(#"{"port": 50000}"#.utf8))
        #expect(partial.port == 50000)
        #expect(partial.isEnabled == false)
        #expect(partial.allowLAN == false)
    }

    // MARK: Addresses and CIDR

    @Test func parsesAddresses() {
        #expect(IPAddress("127.0.0.1")?.isLoopback == true)
        #expect(IPAddress("127.8.9.10")?.isLoopback == true)
        #expect(IPAddress("::1")?.isLoopback == true)
        #expect(IPAddress("[::1]")?.isLoopback == true)
        #expect(IPAddress("::ffff:127.0.0.1")?.isLoopback == true)
        #expect(IPAddress("::ffff:192.168.1.5")?.family == .v4)
        #expect(IPAddress("::ffff:192.168.1.5")?.description == "192.168.1.5")
        #expect(IPAddress("fe80::1%en0")?.family == .v6)
        #expect(IPAddress("192.168.1.1")?.isLoopback == false)
        for invalid in ["", "localhost", "127.1", "256.0.0.1", "1.2.3", "0x7f.0.0.1", "::g", "1.2.3.4.5"] {
            #expect(IPAddress(invalid) == nil, "\(invalid) should not parse")
        }
    }

    @Test(arguments: [
        ("192.168.1.0/24", "192.168.1.77", true),
        ("192.168.1.0/24", "192.168.2.1", false),
        ("10.0.0.0/8", "10.255.3.4", true),
        ("10.0.0.0/8", "11.0.0.1", false),
        ("172.16.0.0/12", "172.31.255.255", true),
        ("172.16.0.0/12", "172.32.0.1", false),
        ("192.168.1.128/25", "192.168.1.127", false),
        ("192.168.1.128/25", "192.168.1.200", true),
        ("10.1.2.3", "10.1.2.3", true),
        ("10.1.2.3", "10.1.2.4", false),
        ("fd00::/8", "fd12:3456::1", true),
        ("fd00::/8", "fe80::1", false),
        ("fe80::/10", "fe80::abcd", true),
        ("fe80::/10", "fec0::1", false),
        ("2001:db8::/32", "2001:db8:ffff::1", true),
        ("2001:db8::/32", "2001:db9::1", false),
        ("192.168.0.0/16", "::ffff:192.168.4.4", true),
        ("::ffff:10.0.0.0/104", "10.9.9.9", true),
        ("192.168.0.0/16", "fd00::1", false),
        ("fd00::/8", "192.168.1.1", false),
    ])
    func cidrMatching(network: String, address: String, expected: Bool) throws {
        let parsed = try #require(IPNetwork(network))
        let candidate = try #require(IPAddress(address))
        #expect(parsed.contains(candidate) == expected)
    }

    @Test func invalidNetworksAreRejected() {
        for invalid in ["192.168.1.0/33", "fd00::/129", "192.168.1.0/", "192.168.1.0/-1", "abc/8", "192.168.1.0/2x", "/8"] {
            #expect(IPNetwork(invalid) == nil, "\(invalid) should not parse")
        }
    }

    @Test func loopbackOnlyPolicy() {
        let policy = RemoteAddressPolicy(allowLAN: false, allowedNetworks: [])
        #expect(policy.allows(IPAddress("127.0.0.1")!))
        #expect(policy.allows(IPAddress("::1")!))
        #expect(!policy.allows(IPAddress("192.168.1.10")!))
        #expect(!policy.allows(IPAddress("10.0.0.2")!))
        #expect(!policy.allows(IPAddress("8.8.8.8")!))
    }

    @Test func lanPolicyDefaultsToPrivateRangesOnly() {
        let policy = RemoteAddressPolicy(allowLAN: true, allowedNetworks: [])
        for allowed in ["127.0.0.1", "192.168.1.10", "10.0.0.2", "172.20.1.1", "169.254.3.3", "fd12::5", "fe80::1"] {
            #expect(policy.allows(IPAddress(allowed)!), "\(allowed) should be allowed")
        }
        for refused in ["8.8.8.8", "100.64.0.1", "100.127.255.254", "172.32.0.1", "2001:4860::8888", "::ffff:8.8.8.8"] {
            #expect(!policy.allows(IPAddress(refused)!), "\(refused) should be refused")
        }
    }

    @Test func explicitAllowlistReplacesPrivateDefaults() {
        let policy = RemoteAddressPolicy(allowLAN: true, allowedNetworks: ["192.168.50.0/24", "fd00:1::/32"])
        #expect(policy.allows(IPAddress("192.168.50.20")!))
        #expect(policy.allows(IPAddress("fd00:1::9")!))
        #expect(policy.allows(IPAddress("127.0.0.1")!))
        #expect(!policy.allows(IPAddress("192.168.1.20")!))
        #expect(!policy.allows(IPAddress("10.0.0.1")!))
    }

    // MARK: Host policy

    @Test func loopbackHostPolicy() {
        let policy = HostPolicy.make(configuration: .enabledLoopback, port: 47821, usesTLS: false,
                                     localAddresses: [IPAddress("192.168.1.4")!], hostNames: ["mac.local"])
        for good in ["localhost:47821", "127.0.0.1:47821", "[::1]:47821", "LOCALHOST:47821"] {
            #expect(policy.allows(good), "\(good) should be accepted")
        }
        for bad in [nil, "", "localhost", "localhost:80", "localhost:47822", "evil.com", "evil.com:47821",
                    "192.168.1.4:47821", "mac.local:47821", "localhost.:47821", "evil.com@localhost:47821",
                    "localhost:47821/path", "127.0.0.1:47821:1", "[::1]", "[::1]x:47821", "localhost:+47821",
                    "127.1:47821", "0.0.0.0:47821"] {
            #expect(!policy.allows(bad), "\(bad ?? "nil") should be refused")
        }
        #expect(policy.expectedOrigin(for: "localhost:47821") == "http://localhost:47821")
    }

    @Test func lanHostPolicyAddsOwnAddressesAndNames() {
        var configuration = RemoteAccessConfiguration.enabledLoopback
        configuration.allowLAN = true
        configuration.additionalHostnames = ["media.home.arpa", "fd00::20"]
        let policy = HostPolicy.make(configuration: configuration, port: 47821, usesTLS: true,
                                     localAddresses: [IPAddress("192.168.1.4")!, IPAddress("fd00::4")!],
                                     hostNames: ["studio.local"])
        for good in ["192.168.1.4:47821", "[fd00::4]:47821", "studio.local:47821", "media.home.arpa:47821",
                     "[fd00::20]:47821", "localhost:47821"] {
            #expect(policy.allows(good), "\(good) should be accepted")
        }
        #expect(!policy.allows("192.168.1.5:47821"))
        #expect(!policy.allows("attacker.example:47821"))
        #expect(policy.expectedOrigin(for: "studio.local:47821") == "https://studio.local:47821")
    }

    @Test func defaultPortMayBeOmitted() {
        let policy = HostPolicy(port: 443, usesTLS: true, names: ["localhost"])
        #expect(policy.allows("localhost"))
        #expect(policy.allows("localhost:443"))
        #expect(policy.expectedOrigin(for: "localhost") == "https://localhost")
    }

    @Test func localInterfacesIncludeLoopback() {
        #expect(LocalInterfaces.addresses().contains { $0.isLoopback })
    }
}
