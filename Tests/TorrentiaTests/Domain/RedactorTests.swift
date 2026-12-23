import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Redaction of secrets and personal data")
struct RedactorTests {
    private let redactor = Redactor(homeDirectory: "/Users/alice", maskIPAddresses: true)
    private let keepIPs = Redactor(homeDirectory: "/Users/alice", maskIPAddresses: false)

    /// The placeholder as it appears inside a URL (URLComponents percent-encodes it).
    private static let encoded = "%E2%80%B9redacted%E2%80%BA"

    @Test("Sensitive query values are replaced, others kept", arguments: [
        "passkey", "PassKey", "token", "auth", "authkey", "access_token", "api_key", "secret", "sig",
        "torrent_pass", "password", "uid", "rsskey", "cookie",
    ])
    func sensitiveQuery(key: String) {
        let output = redactor.redact("https://tracker.example/announce?\(key)=S3cr3tValue&info_hash=abc&peer_id=xyz")
        #expect(!output.contains("S3cr3tValue"))
        #expect(output.contains("\(key)=\(Self.encoded)"))
        #expect(output.contains("info_hash=abc"))
        #expect(output.contains("peer_id=xyz"))
    }

    @Test("Passkeys embedded as path segments are removed")
    func pathPasskey() {
        let passkey = "0123456789abcdef0123456789abcdef"
        let output = redactor.redact("https://tracker.example.org/announce/\(passkey)/stats")
        #expect(output == "https://tracker.example.org/announce/\(Self.encoded)/stats")

        let prefixed = redactor.redact("udp://tracker.example:6969/\(passkey)/announce")
        #expect(!prefixed.contains(passkey))
        #expect(prefixed.hasPrefix("udp://tracker.example:6969/"))
    }

    @Test("Ordinary path segments survive", arguments: [
        "https://example.com/announce", "https://example.com/downloads/ubuntu-24.04-desktop-amd64.iso",
        "https://example.com/abcdefghijklmnopqrstuvwxyz",   // long, but no digits
        "https://example.com/v1/123",                        // digits, but short
    ])
    func ordinarySegments(url: String) {
        #expect(redactor.redact(url) == url)
    }

    @Test("User info is replaced and passwords dropped")
    func userInfo() {
        let output = redactor.redact("https://bob:hunter2@host.example/path")
        #expect(!output.contains("hunter2"))
        #expect(!output.contains("bob"))
        #expect(output == "https://\(Self.encoded)@host.example/path")
    }

    @Test("Magnet trackers are redacted but the info hash is kept")
    func magnet() {
        let hash = Sample.v1
        let magnet = "magnet:?xt=urn:btih:\(hash)&dn=Linux&tr=https%3A%2F%2Ft.example%2Fannounce%3Fpasskey%3Dsecret99&tr.1=udp%3A%2F%2Fu.example%3A80%2F0123456789abcdef0123456789abcdef"
        let output = redactor.redact(magnet)
        #expect(output.hasPrefix("magnet:?xt=urn:btih:\(hash)&dn=Linux&tr="))
        #expect(!output.contains("secret99"))
        #expect(!output.contains("0123456789abcdef0123456789abcdef"))
        #expect(output.contains("tr.1=udp://u.example:80/"))
    }

    @Test("Malformed magnet tracker parameters don't crash")
    func malformedMagnet() {
        let magnet = "magnet:?xt=urn:btih:\(Sample.v1)&tr.1&tr"
        #expect(redactor.redact(magnet) == magnet)
    }

    @Test("IPv4 addresses keep the first two octets")
    func ipv4() {
        #expect(redactor.redact("peer 192.168.1.20 connected") == "peer 192.168.x.x connected")
        #expect(redactor.redact("http://10.0.0.1:8080/announce") == "http://10.0.x.x:8080/announce")
        #expect(keepIPs.redact("peer 192.168.1.20 connected") == "peer 192.168.1.20 connected")
    }

    @Test("IPv6 addresses keep the first hextet")
    func ipv6() {
        #expect(redactor.redact("from 2001:db8:85a3::8a2e:370:7334 ok") == "from 2001:x:x::x ok")
        #expect(redactor.redact("fe80::1:2:3") == "fe80:x:x::x")
        #expect(keepIPs.redact("from 2001:db8:85a3::8a2e:370:7334 ok") == "from 2001:db8:85a3::8a2e:370:7334 ok")
        // Clock times are not mistaken for addresses.
        #expect(redactor.redact("at 12:34:56") == "at 12:34:56")
    }

    @Test("The home directory becomes ~")
    func home() {
        #expect(redactor.redact("/Users/alice/Downloads/file.iso") == "~/Downloads/file.iso")
        #expect(redactor.redact("saved to /Users/alice and /Users/alice/Movies") == "saved to ~ and ~/Movies")
        #expect(redactor.redact("/Users/bob/file") == "/Users/bob/file")
        // A root or empty home directory must not rewrite every path.
        #expect(Redactor(homeDirectory: "/", maskIPAddresses: false).redact("/etc/hosts") == "/etc/hosts")
        #expect(Redactor(homeDirectory: "", maskIPAddresses: false).redact("/etc/hosts") == "/etc/hosts")
    }

    @Test("Every URL in a block of text is redacted and the text around it kept")
    func multipleURLs() {
        let text = "a https://x.example/?passkey=1111aaaa b udp://y.example:80/announce?pk=2222bbbb c\nwss://z.example/?token=3333cccc"
        let output = redactor.redact(text)
        for secret in ["1111aaaa", "2222bbbb", "3333cccc"] { #expect(!output.contains(secret)) }
        #expect(output.hasPrefix("a https://x.example/?passkey="))
        #expect(output.contains(" b udp://y.example:80/announce?pk="))
        #expect(output.contains(" c\nwss://z.example/?token="))
    }

    @Test("Plain text is unchanged", arguments: [
        "Nothing to see here: just words.", "", "Ratio 1.25, 42 peers, version 2.1.2", "C:\\Temp\\file.txt",
    ])
    func plainText(text: String) {
        #expect(redactor.redact(text) == text)
    }

    @Test("redact(url:) matches redact(_:) for a URL")
    func redactURL() throws {
        let url = try #require(URL(string: "https://tracker.example/announce?passkey=abc123&x=1"))
        #expect(redactor.redact(url: url) == "https://tracker.example/announce?passkey=\(Self.encoded)&x=1")
        #expect(!redactor.redact(url: url).contains("abc123"))
    }

    @Test("Redaction is stable when applied twice")
    func idempotent() {
        let text = "announce https://t.example/0123456789abcdef0123456789abcdef/a?passkey=zzz from 10.1.2.3 in /Users/alice/x"
        let once = redactor.redact(text)
        #expect(redactor.redact(once) == once)
    }
}
