import Foundation

/// A single observation from inspecting torrent metadata before it is added.
public struct SecurityFinding: Sendable, Hashable, Identifiable {
    public enum Severity: Int, Sendable, Comparable, CaseIterable {
        case info = 0, caution = 1, warning = 2, critical = 3
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }

        public var symbolName: String {
            switch self {
            case .info: "info.circle"
            case .caution: "exclamationmark.circle"
            case .warning: "exclamationmark.triangle"
            case .critical: "exclamationmark.octagon"
            }
        }
        public var label: String {
            switch self {
            case .info: String(localized: "Note")
            case .caution: String(localized: "Caution")
            case .warning: String(localized: "Warning")
            case .critical: String(localized: "Critical")
            }
        }
    }

    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case executable, script, installer, windowsExecutable, diskImage
        case doubleExtension, confusableCharacters, bidiOverride, hiddenFile
        case absolutePath, pathTraversal, symlink, unsafeName
        case excessiveFileCount, deepNesting, malformedMetadata, destinationConflict, executableAttribute
    }

    public var kind: Kind
    public var severity: Severity
    public var title: String
    public var detail: String
    /// Affected file paths (sanitised for display), capped to keep the UI responsive.
    public var paths: [String]
    public var affectedCount: Int

    public var id: String { kind.rawValue }
}

public struct SecurityReport: Sendable, Hashable {
    public var findings: [SecurityFinding]
    public var inspectedFileCount: Int

    public var highestSeverity: SecurityFinding.Severity? { findings.map(\.severity).max() }
    public var hasWarnings: Bool { (highestSeverity ?? .info) >= .warning }

    /// Plain statement shown under every report. Torrentia never labels content "safe".
    public static let disclaimer = String(localized: "Torrentia verifies that downloaded pieces match the torrent’s hashes, but it can’t tell whether the content itself is benign. Only open files from sources you trust.")
}

/// Inspects torrent metadata locally for risky content. Pure and deterministic.
public enum SecurityInspector {
    public static let nativeExecutableExtensions: Set<String> = [
        "app", "command", "tool", "terminal", "workflow", "action", "dylib", "bundle", "kext",
        "plugin", "prefpane", "saver", "qlgenerator", "osax", "xpc", "systemextension",
    ]
    public static let scriptExtensions: Set<String> = [
        "sh", "bash", "zsh", "csh", "ksh", "fish", "py", "pyc", "pl", "rb", "php", "js", "jse", "mjs",
        "scpt", "scptd", "applescript", "jar", "ps1", "psm1", "vbs", "vbe", "wsf", "wsh", "lua", "tcl",
    ]
    public static let installerExtensions: Set<String> = ["pkg", "mpkg"]
    public static let windowsExecutableExtensions: Set<String> = [
        "exe", "msi", "bat", "cmd", "com", "scr", "pif", "cpl", "dll", "lnk", "hta", "reg", "msp", "appx",
    ]
    public static let diskImageExtensions: Set<String> = ["dmg", "iso", "img", "sparseimage", "sparsebundle"]
    static let innocentLookingExtensions: Set<String> = [
        "mp4", "mkv", "avi", "mov", "m4v", "wmv", "mp3", "flac", "m4a", "wav", "aac", "ogg",
        "pdf", "doc", "docx", "txt", "rtf", "epub", "jpg", "jpeg", "png", "gif", "heic", "srt", "zip",
    ]

    public static let fileCountCaution = 5_000
    public static let fileCountWarning = 50_000
    static let pathSampleLimit = 25

    public static func inspect(
        files: [TorrentFileInfo],
        existingRelativePaths: Set<String> = [],
        malformedReason: String? = nil
    ) -> SecurityReport {
        var buckets: [SecurityFinding.Kind: [String]] = [:]
        func note(_ kind: SecurityFinding.Kind, _ path: String) { buckets[kind, default: []].append(path) }

        var maxDepth = 0
        for file in files where !file.attributes.contains(.padFile) {
            let sanitized = PathSanitizer.sanitize(file.rawPath)
            let display = sanitized.path
            maxDepth = max(maxDepth, sanitized.components.count)

            if sanitized.issues.contains(.absolutePath) { note(.absolutePath, display) }
            if sanitized.issues.contains(.traversal) { note(.pathTraversal, display) }
            if sanitized.issues.contains(.bidirectionalOverride) { note(.bidiOverride, display) }
            if sanitized.issues.contains(.invisibleCharacters) { note(.confusableCharacters, display) }
            if !sanitized.issues.isDisjoint(with: [.controlCharacters, .reservedName, .invalidCharacters, .trailingDotOrSpace, .componentTooLong]) {
                note(.unsafeName, display)
            }
            if sanitized.issues.contains(.hiddenComponent) || file.attributes.contains(.hidden) {
                note(.hiddenFile, display)
            }
            if file.attributes.contains(.symlink) { note(.symlink, display) }
            if file.attributes.contains(.executable) { note(.executableAttribute, display) }

            for component in sanitized.components where hasMixedScripts(component) {
                note(.confusableCharacters, display)
                break
            }

            // Bundles (Foo.app/Contents/...) count once, at the bundle.
            let lowerComponents = sanitized.components.map { $0.lowercased() }
            if let bundle = lowerComponents.dropLast().first(where: { nativeExecutableExtensions.contains(($0 as NSString).pathExtension) }) {
                note(.executable, bundle)
                continue
            }

            let name = sanitized.components.last ?? ""
            let exts = extensions(of: name)
            guard let last = exts.last else { continue }
            if nativeExecutableExtensions.contains(last) { note(.executable, display) }
            else if scriptExtensions.contains(last) { note(.script, display) }
            else if installerExtensions.contains(last) { note(.installer, display) }
            else if windowsExecutableExtensions.contains(last) { note(.windowsExecutable, display) }
            else if diskImageExtensions.contains(last) { note(.diskImage, display) }

            if exts.count >= 2 {
                let previous = exts[exts.count - 2]
                let risky = nativeExecutableExtensions.union(scriptExtensions).union(windowsExecutableExtensions)
                    .union(installerExtensions)
                if risky.contains(last), innocentLookingExtensions.contains(previous) {
                    note(.doubleExtension, display)
                }
            }
            // Many spaces before an extension hides it in narrow columns ("movie.mp4          .exe").
            if name.range(of: #"\s{6,}\.[A-Za-z0-9]{1,6}$"#, options: .regularExpression) != nil {
                note(.doubleExtension, display)
            }
        }

        for path in existingRelativePaths { note(.destinationConflict, path) }

        var findings: [SecurityFinding] = []
        func add(_ kind: SecurityFinding.Kind, _ severity: SecurityFinding.Severity, _ title: String, _ detail: String) {
            guard let paths = buckets[kind], !paths.isEmpty else { return }
            let unique = Array(NSOrderedSet(array: paths)) as? [String] ?? paths
            findings.append(SecurityFinding(kind: kind, severity: severity, title: title, detail: detail,
                                            paths: Array(unique.prefix(pathSampleLimit)), affectedCount: unique.count))
        }

        add(.pathTraversal, .critical, String(localized: "Paths try to leave the download folder"),
            String(localized: "Some file paths contain “..” components. Torrentia removes them so every file stays inside the destination you choose."))
        add(.absolutePath, .critical, String(localized: "Absolute file paths"),
            String(localized: "Some paths start at the root of a disk. Torrentia rewrites them relative to the destination."))
        add(.bidiOverride, .critical, String(localized: "Hidden text-direction characters"),
            String(localized: "Right-to-left override characters can make “exe.mp4” look like “4pm.exe”. They’re removed from file names on disk."))
        add(.doubleExtension, .critical, String(localized: "Misleading double extensions"),
            String(localized: "A file looks like media or a document but its real extension is executable."))
        add(.executable, .warning, String(localized: "Contains Mac apps or executables"),
            String(localized: "Downloaded apps keep the macOS quarantine flag, so Gatekeeper checks them before they first open."))
        add(.installer, .warning, String(localized: "Contains installer packages"),
            String(localized: "Installer packages can modify your system. Open them only if you trust the source."))
        add(.script, .warning, String(localized: "Contains scripts"),
            String(localized: "Scripts can run commands on your Mac when opened. Torrentia never runs downloaded files."))
        add(.symlink, .warning, String(localized: "Contains symbolic links"),
            String(localized: "Symbolic links can point outside the torrent. libtorrent confines them to the torrent’s folder."))
        add(.confusableCharacters, .warning, String(localized: "Look-alike or invisible characters"),
            String(localized: "Names mix alphabets or include zero-width characters, which can disguise a file’s real name."))
        add(.windowsExecutable, .caution, String(localized: "Contains Windows programs"),
            String(localized: "These can’t run on macOS directly, but may be unwanted."))
        add(.diskImage, .caution, String(localized: "Contains disk images"),
            String(localized: "Disk images can contain apps. macOS checks their contents when you open them."))
        add(.unsafeName, .caution, String(localized: "Names that need cleaning up"),
            String(localized: "Some names contain control characters, reserved words, or invalid characters and will be adjusted on disk."))
        add(.executableAttribute, .caution, String(localized: "Files marked executable"),
            String(localized: "The torrent asks for some files to be executable."))
        add(.hiddenFile, .info, String(localized: "Hidden files"),
            String(localized: "Some files start with a dot and won’t appear in Finder by default."))
        add(.destinationConflict, .caution, String(localized: "Files already exist at the destination"),
            String(localized: "Existing files will be checked against the torrent. Matching pieces are reused; mismatched data is re-downloaded."))

        let count = files.filter { !$0.attributes.contains(.padFile) }.count
        if count >= fileCountCaution {
            findings.append(SecurityFinding(
                kind: .excessiveFileCount, severity: count >= fileCountWarning ? .warning : .caution,
                title: String(localized: "Unusually many files"),
                detail: String(localized: "This torrent has \(count) files. Very large file counts can slow Finder and backups."),
                paths: [], affectedCount: count))
        }
        if maxDepth > 24 {
            findings.append(SecurityFinding(
                kind: .deepNesting, severity: .caution, title: String(localized: "Deeply nested folders"),
                detail: String(localized: "Folders are nested \(maxDepth) levels deep."), paths: [], affectedCount: maxDepth))
        }
        if let malformedReason {
            findings.append(SecurityFinding(
                kind: .malformedMetadata, severity: .critical, title: String(localized: "Malformed metadata"),
                detail: malformedReason, paths: [], affectedCount: 1))
        }

        findings.sort { ($0.severity, $1.title) > ($1.severity, $0.title) }
        return SecurityReport(findings: findings, inspectedFileCount: count)
    }

    /// Extensions from the end of a file name, lowercased ("a.tar.gz" → ["tar", "gz"]).
    static func extensions(of name: String) -> [String] {
        let parts = name.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1 else { return [] }
        return parts.dropFirst().suffix(3).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty && $0.count <= 12 }
    }

    /// Detects words that mix Latin with Cyrillic or Greek letters (e.g. "pаypal" with a Cyrillic "а").
    public static func hasMixedScripts(_ text: String) -> Bool {
        for word in text.split(whereSeparator: { !$0.isLetter }) {
            var latin = false, cyrillic = false, greek = false
            for scalar in word.unicodeScalars {
                switch scalar.value {
                case 0x41...0x5A, 0x61...0x7A: latin = true
                case 0x0400...0x04FF: cyrillic = true
                case 0x0370...0x03FF: greek = true
                default: break
                }
            }
            if latin && (cyrillic || greek) { return true }
        }
        return false
    }
}
