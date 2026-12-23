import Foundation

/// Removes secrets and personal data from text before it is logged, shown in diagnostics,
/// or exported. Private-tracker passkeys commonly appear in announce URL paths and query
/// strings, so both are handled.
public struct Redactor: Sendable {
    public static let placeholder = "‹redacted›"
    static let encodedPlaceholder = "%E2%80%B9redacted%E2%80%BA"

    static let sensitiveQueryKeys: Set<String> = [
        "passkey", "pk", "key", "authkey", "auth", "token", "access_token", "api_key", "apikey",
        "secret", "sig", "signature", "session", "sid", "uid", "pid", "torrent_pass", "password", "pass",
        "user", "username", "hash_key", "rsskey", "cookie",
    ]

    // Compiled once: redaction runs for every log line and diagnostics row.
    static let urlPattern = try! NSRegularExpression(pattern: #"(?i)\b(?:https?|udp|wss?|magnet):[^\s"'<>]+"#)
    static let ipv4Pattern = try! NSRegularExpression(pattern: #"\b(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}\b"#)
    static let ipv6Pattern = try! NSRegularExpression(pattern: #"\b([0-9a-fA-F]{1,4}):(?:[0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}\b"#)

    public var homeDirectory: String
    public var maskIPAddresses: Bool

    public init(homeDirectory: String = NSHomeDirectory(), maskIPAddresses: Bool = true) {
        self.homeDirectory = homeDirectory
        self.maskIPAddresses = maskIPAddresses
    }

    public func redact(_ text: String) -> String {
        var result = text
        result = redactURLs(in: result)
        if maskIPAddresses { result = maskIPs(in: result) }
        result = redactHome(in: result)
        return result
    }

    /// Redacts a single URL: user info, sensitive query values, and passkey-like path segments.
    public func redact(url: URL) -> String { redactURLString(url.absoluteString) }

    func redactURLs(in text: String) -> String {
        let regex = Self.urlPattern
        let ns = text as NSString
        var output = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            output += redactURLString(ns.substring(with: match.range))
            cursor = match.range.location + match.range.length
        }
        output += ns.substring(from: cursor)
        return output
    }

    func redactURLString(_ string: String) -> String {
        if string.lowercased().hasPrefix("magnet:") {
            // Keep the info hash (public), redact tracker URLs inside tr= parameters.
            return string.split(separator: "&", omittingEmptySubsequences: false).map { part -> String in
                let lower = part.lowercased()
                if lower.hasPrefix("tr=") || lower.hasPrefix("tr."), let eq = part.firstIndex(of: "=") {
                    let value = String(part[part.index(after: eq)...])
                    let decoded = value.removingPercentEncoding ?? value
                    return part[..<eq] + "=" + redactURLString(decoded)
                }
                return String(part)
            }.joined(separator: "&")
        }
        guard var components = URLComponents(string: string) else { return string }
        if components.user != nil || components.password != nil {
            components.user = Self.placeholder
            components.password = nil
        }
        if let items = components.queryItems {
            components.queryItems = items.map { item in
                Self.sensitiveQueryKeys.contains(item.name.lowercased())
                    ? URLQueryItem(name: item.name, value: Self.placeholder) : item
            }
        }
        // Passkeys embedded as path segments: /announce/<32+ hex or base64-ish token>/...
        let segments = components.path.split(separator: "/", omittingEmptySubsequences: false).map { seg -> String in
            let s = String(seg)
            if s.count >= 16, s.range(of: #"^[A-Za-z0-9_\-]{16,}$"#, options: .regularExpression) != nil,
               s.rangeOfCharacter(from: .decimalDigits) != nil {
                return Self.placeholder
            }
            return s
        }
        // The placeholder isn't ASCII, so it must be percent-encoded like every other segment:
        // URLComponents traps when `percentEncodedPath` contains unencoded characters.
        components.percentEncodedPath = segments.map {
            $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? Self.encodedPlaceholder
        }.joined(separator: "/")
        return components.string ?? string
    }

    func redactHome(in text: String) -> String {
        guard !homeDirectory.isEmpty, homeDirectory != "/" else { return text }
        return text.replacingOccurrences(of: homeDirectory, with: "~")
    }

    func maskIPs(in text: String) -> String {
        var result = text
        // IPv4: keep the first two octets for diagnostics value, mask the rest.
        result = Self.ipv4Pattern.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length),
                                                           withTemplate: "$1.$2.x.x")
        // IPv6: keep the first hextet only.
        result = Self.ipv6Pattern.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length),
                                                           withTemplate: "$1:x:x::x")
        return result
    }
}
