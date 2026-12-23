import Foundation

/// Issues found while sanitising a path from untrusted torrent metadata.
public enum PathIssue: String, Sendable, Hashable, Codable, CaseIterable {
    case absolutePath
    case traversal
    case controlCharacters
    case bidirectionalOverride
    case invisibleCharacters
    case reservedName
    case invalidCharacters
    case trailingDotOrSpace
    case emptyComponent
    case componentTooLong
    case tooDeep
    case hiddenComponent
}

public struct SanitizedPath: Sendable, Hashable {
    public var components: [String]
    public var issues: Set<PathIssue>
    public var path: String { components.joined(separator: "/") }
}

/// Converts untrusted torrent paths into safe relative paths that can never escape the
/// destination directory, and reports anything suspicious that was changed.
///
/// libtorrent performs its own sanitising when writing to disk; Torrentia repeats the
/// analysis on the *raw* metadata so the Security Center can explain what was wrong.
public enum PathSanitizer {
    public static let maximumComponentBytes = 255
    public static let maximumDepth = 64

    static let bidiControls: Set<Unicode.Scalar> = [
        "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
        "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{200E}", "\u{200F}", "\u{061C}",
    ]
    static let invisible: Set<Unicode.Scalar> = [
        "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}", "\u{00AD}", "\u{180E}",
    ]
    static let reservedNames: Set<String> = [
        "con", "prn", "aux", "nul", "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
        "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9",
    ]

    public static func sanitize(_ rawPath: String) -> SanitizedPath {
        var issues = Set<PathIssue>()
        if rawPath.hasPrefix("/") || rawPath.hasPrefix("\\") || rawPath.hasPrefix("~")
            || rawPath.range(of: #"^[A-Za-z]:[\\/]"#, options: .regularExpression) != nil {
            issues.insert(.absolutePath)
        }
        let separators = CharacterSet(charactersIn: "/\\")
        var components: [String] = []
        for raw in rawPath.components(separatedBy: separators) {
            if raw.isEmpty || raw == "." {
                if !raw.isEmpty { issues.insert(.emptyComponent) }
                continue
            }
            if raw == ".." {
                issues.insert(.traversal)
                continue
            }
            let (clean, componentIssues) = sanitizeComponent(raw)
            issues.formUnion(componentIssues)
            if clean.isEmpty { issues.insert(.emptyComponent); continue }
            components.append(clean)
        }
        if components.count > maximumDepth {
            issues.insert(.tooDeep)
            components = Array(components.prefix(maximumDepth))
        }
        if components.isEmpty { components = ["_"] }
        return SanitizedPath(components: components, issues: issues)
    }

    public static func sanitizeComponent(_ component: String) -> (String, Set<PathIssue>) {
        var issues = Set<PathIssue>()
        var scalars = String.UnicodeScalarView()
        for scalar in component.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v) {
                issues.insert(.controlCharacters)
                scalars.append("_")
            } else if bidiControls.contains(scalar) {
                issues.insert(.bidirectionalOverride)
            } else if invisible.contains(scalar) {
                issues.insert(.invisibleCharacters)
            } else if scalar == ":" {
                // Finder presents ':' as '/', which would mislead the user about hierarchy.
                issues.insert(.invalidCharacters)
                scalars.append("_")
            } else {
                scalars.append(scalar)
            }
        }
        var clean = String(scalars).precomposedStringWithCanonicalMapping

        if clean.hasPrefix(".") && clean != "." && clean != ".." { issues.insert(.hiddenComponent) }

        while let last = clean.last, last == "." || last == " " {
            issues.insert(.trailingDotOrSpace)
            clean.removeLast()
        }
        let base = (clean as NSString).deletingPathExtension.lowercased()
        if reservedNames.contains(base) || reservedNames.contains(clean.lowercased()) {
            issues.insert(.reservedName)
            clean = "_" + clean
        }
        if clean.utf8.count > maximumComponentBytes {
            issues.insert(.componentTooLong)
            clean = truncatePreservingExtension(clean, maxBytes: maximumComponentBytes)
        }
        return (clean, issues)
    }

    static func truncatePreservingExtension(_ name: String, maxBytes: Int) -> String {
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty || ext.utf8.count > 16 ? "" : "." + ext
        var stem = ext.isEmpty || suffix.isEmpty ? name : (name as NSString).deletingPathExtension
        while stem.utf8.count + suffix.utf8.count > maxBytes, !stem.isEmpty { stem.removeLast() }
        return stem + suffix
    }

    /// Returns true when `candidate`, resolved against `root`, stays inside `root`.
    public static func isContained(_ candidate: String, in root: URL) -> Bool {
        // Resolve the root once and join the candidate to the *resolved* root, so both sides
        // are compared in the same form (resolving only the root made every candidate under a
        // symlinked root, or under /private, look like it escaped).
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = resolvedRoot.path
        let full = resolvedRoot.appendingPathComponent(candidate).standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return full == rootPath || full.hasPrefix(prefix)
    }
}
