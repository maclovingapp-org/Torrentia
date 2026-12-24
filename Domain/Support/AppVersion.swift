import Foundation

/// The running application's version, read from the bundle.
public struct AppVersion: Sendable, Equatable, CustomStringConvertible {
    public var marketing: String
    public var build: String

    public init(marketing: String, build: String) { self.marketing = marketing; self.build = build }

    public init(bundle: Bundle = .main) {
        marketing = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    /// "1.2.3 (45)"
    public var description: String { "\(marketing) (\(build))" }

    public static let engineDescription = "libtorrent-rasterbar 2.1.3"
    public static let engineCommit = "87b77c039e98200e0e7625ddc5bdc55b44c7f2c1"
}

/// A semantic version (MAJOR.MINOR.PATCH with optional pre-release suffix).
public struct SemanticVersion: Sendable, Equatable, Comparable, CustomStringConvertible {
    public var major: Int, minor: Int, patch: Int
    public var prerelease: String?

    public init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep empty pieces so "", "-1.2.3" and "1.2.3-" are rejected instead of crashing or
        // silently dropping the dash.
        let mainAndPre = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let numbers = mainAndPre[0].split(separator: ".").map { Int($0) }
        guard numbers.count == 3, let a = numbers[0], let b = numbers[1], let c = numbers[2], a >= 0, b >= 0, c >= 0 else { return nil }
        major = a; minor = b; patch = c
        prerelease = mainAndPre.count > 1 ? mainAndPre[1] : nil
        if let pre = prerelease, pre.isEmpty || pre.range(of: #"^[0-9A-Za-z.\-]+$"#, options: .regularExpression) == nil { return nil }
    }

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major; self.minor = minor; self.patch = patch; self.prerelease = prerelease
    }

    public var description: String { "\(major).\(minor).\(patch)" + (prerelease.map { "-\($0)" } ?? "") }

    public enum Bump: String, Sendable { case major, minor, patch }
    public func bumped(_ bump: Bump) -> SemanticVersion {
        switch bump {
        case .major: SemanticVersion(major: major + 1, minor: 0, patch: 0)
        case .minor: SemanticVersion(major: major, minor: minor + 1, patch: 0)
        case .patch: SemanticVersion(major: major, minor: minor, patch: patch + 1)
        }
    }

    public static func < (l: SemanticVersion, r: SemanticVersion) -> Bool {
        if (l.major, l.minor, l.patch) != (r.major, r.minor, r.patch) {
            return (l.major, l.minor, l.patch) < (r.major, r.minor, r.patch)
        }
        switch (l.prerelease, r.prerelease) {
        case (nil, nil): return false
        case (nil, _): return false        // release > pre-release
        case (_, nil): return true
        case let (a?, b?): return a.compare(b, options: .numeric) == .orderedAscending
        }
    }
}

/// Checks that every place a version is recorded agrees. Used by a unit test and by
/// `script/release.sh` (through the test) so a release can't ship mismatched numbers.
public enum VersionConsistency {
    public struct Sources: Sendable {
        public var versionFile: String
        public var xcconfig: String
        public var bundleMarketing: String?
        public var bundleBuild: String?
        public init(versionFile: String, xcconfig: String, bundleMarketing: String? = nil, bundleBuild: String? = nil) {
            self.versionFile = versionFile; self.xcconfig = xcconfig
            self.bundleMarketing = bundleMarketing; self.bundleBuild = bundleBuild
        }
    }

    public static func xcconfigValue(_ key: String, in text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            let parts = trimmed.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == key { return parts[1] }
        }
        return nil
    }

    /// Returns human-readable mismatches; empty means consistent.
    public static func problems(_ s: Sources) -> [String] {
        var problems: [String] = []
        let fileVersion = s.versionFile.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SemanticVersion(fileVersion) != nil else { return ["VERSION file is not a semantic version: \(fileVersion)"] }
        guard let marketing = xcconfigValue("MARKETING_VERSION", in: s.xcconfig) else { return ["MARKETING_VERSION missing"] }
        guard let build = xcconfigValue("CURRENT_PROJECT_VERSION", in: s.xcconfig) else { return ["CURRENT_PROJECT_VERSION missing"] }
        if marketing != fileVersion { problems.append("VERSION (\(fileVersion)) ≠ MARKETING_VERSION (\(marketing))") }
        if Int(build) == nil || Int(build)! < 1 { problems.append("CURRENT_PROJECT_VERSION must be a positive integer, got \(build)") }
        if let bm = s.bundleMarketing, bm != marketing { problems.append("Bundle version \(bm) ≠ MARKETING_VERSION \(marketing)") }
        if let bb = s.bundleBuild, bb != build { problems.append("Bundle build \(bb) ≠ CURRENT_PROJECT_VERSION \(build)") }
        return problems
    }
}
