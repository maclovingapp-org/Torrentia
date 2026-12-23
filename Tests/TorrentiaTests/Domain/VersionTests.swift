import Foundation
import Testing
@testable import TorrentiaDomain

private final class TestBundleToken {}

@Suite("Semantic versions")
struct SemanticVersionTests {
    @Test("Valid versions parse", arguments: [
        ("1.2.3", "1.2.3"), ("0.0.0", "0.0.0"), (" 10.20.30\n", "10.20.30"), ("1.0.0-beta", "1.0.0-beta"),
        ("1.0.0-rc.1", "1.0.0-rc.1"), ("2.0.0-alpha-2", "2.0.0-alpha-2"),
    ])
    func valid(text: String, description: String) throws {
        #expect(try #require(SemanticVersion(text)).description == description)
    }

    @Test("Invalid versions are rejected without crashing", arguments: [
        "", " ", "-", "1", "1.2", "1.2.3.4", "a.b.c", "1.2.x", "-1.2.3", "1.-2.3", "1.2.3-", "1.2.3-rc+1",
        "1.2.3-beta!", "1..3", "v1.2.3",
    ])
    func invalid(text: String) {
        #expect(SemanticVersion(text) == nil)
    }

    @Test("Ordering follows semver precedence")
    func ordering() throws {
        let ordered = ["0.9.9", "1.0.0-alpha", "1.0.0-alpha.2", "1.0.0-alpha.10", "1.0.0-beta", "1.0.0-rc.1", "1.0.0",
                       "1.0.1", "1.2.0", "1.10.0", "2.0.0"]
        let versions = try ordered.map { try #require(SemanticVersion($0)) }
        for (lower, higher) in zip(versions, versions.dropFirst()) {
            #expect(lower < higher, "\(lower) should precede \(higher)")
            #expect(!(higher < lower))
        }
        #expect(versions.shuffled().sorted() == versions)
    }

    @Test("A pre-release is lower than its release, never equal")
    func prereleaseVsRelease() throws {
        let pre = try #require(SemanticVersion("1.0.0-beta"))
        let release = try #require(SemanticVersion("1.0.0"))
        #expect(pre < release)
        #expect(!(release < pre))
        #expect(pre != release)
        #expect(SemanticVersion("1.2.3") == SemanticVersion(major: 1, minor: 2, patch: 3))
    }

    @Test("Bumping resets lower components and drops the pre-release")
    func bumping() throws {
        let version = try #require(SemanticVersion("1.2.3-beta"))
        #expect(version.bumped(.major).description == "2.0.0")
        #expect(version.bumped(.minor).description == "1.3.0")
        #expect(version.bumped(.patch).description == "1.2.4")
        #expect(SemanticVersion(major: 0, minor: 9, patch: 9).bumped(.patch) > SemanticVersion(major: 0, minor: 9, patch: 9))
    }

    @Test("App version description")
    func appVersion() {
        #expect(AppVersion(marketing: "1.2.3", build: "45").description == "1.2.3 (45)")
        #expect(!AppVersion.engineDescription.isEmpty)
        #expect(AppVersion.engineCommit.count == 40)
    }
}

@Suite("Version synchronisation")
struct VersionConsistencyTests {
    private let goodConfig = """
    // Single build-settings source of truth.
    MARKETING_VERSION = 1.2.3
    CURRENT_PROJECT_VERSION = 7
    """

    @Test("Matching sources have no problems")
    func consistent() {
        #expect(VersionConsistency.problems(.init(versionFile: "1.2.3\n", xcconfig: goodConfig)).isEmpty)
        #expect(VersionConsistency.problems(.init(versionFile: "1.2.3", xcconfig: goodConfig,
                                                  bundleMarketing: "1.2.3", bundleBuild: "7")).isEmpty)
    }

    @Test("A VERSION / MARKETING_VERSION mismatch is reported")
    func marketingMismatch() {
        let problems = VersionConsistency.problems(.init(versionFile: "1.2.4", xcconfig: goodConfig))
        #expect(problems.count == 1)
        #expect(problems.first?.contains("1.2.4") == true)
        #expect(problems.first?.contains("1.2.3") == true)
    }

    @Test("Bundle values must match the xcconfig")
    func bundleMismatch() {
        let problems = VersionConsistency.problems(.init(versionFile: "1.2.3", xcconfig: goodConfig,
                                                         bundleMarketing: "1.2.2", bundleBuild: "8"))
        #expect(problems.count == 2)
    }

    @Test("The build number must be a positive integer", arguments: ["0", "-1", "abc", "1.5", ""])
    func badBuild(build: String) {
        let config = "MARKETING_VERSION = 1.2.3\nCURRENT_PROJECT_VERSION = \(build)"
        #expect(VersionConsistency.problems(.init(versionFile: "1.2.3", xcconfig: config)).count == 1)
    }

    @Test("Missing or invalid values stop early with one message")
    func missing() {
        #expect(VersionConsistency.problems(.init(versionFile: "banana", xcconfig: goodConfig)).count == 1)
        #expect(VersionConsistency.problems(.init(versionFile: "", xcconfig: goodConfig)).count == 1)
        #expect(VersionConsistency.problems(.init(versionFile: "1.2.3", xcconfig: "CURRENT_PROJECT_VERSION = 1"))
                == ["MARKETING_VERSION missing"])
        #expect(VersionConsistency.problems(.init(versionFile: "1.2.3", xcconfig: "MARKETING_VERSION = 1.2.3"))
                == ["CURRENT_PROJECT_VERSION missing"])
    }

    @Test("xcconfig parsing ignores comments and tolerates spacing")
    func xcconfigParsing() {
        let text = """
        // MARKETING_VERSION = 9.9.9
          MARKETING_VERSION=1.0.0
        OTHER_MARKETING_VERSION = 5.0.0
        CURRENT_PROJECT_VERSION =   12
        """
        #expect(VersionConsistency.xcconfigValue("MARKETING_VERSION", in: text) == "1.0.0")
        #expect(VersionConsistency.xcconfigValue("CURRENT_PROJECT_VERSION", in: text) == "12")
        #expect(VersionConsistency.xcconfigValue("MISSING", in: text) == nil)
    }

    // MARK: Release gate

    /// Walks up from this source file to the directory containing `VERSION` and `project.yml`.
    private static func repositoryRoot(from file: String = #filePath) -> URL? {
        var directory = URL(fileURLWithPath: file).deletingLastPathComponent()
        while directory.path != "/" {
            let fm = FileManager.default
            if fm.fileExists(atPath: directory.appendingPathComponent("VERSION").path),
               fm.fileExists(atPath: directory.appendingPathComponent("project.yml").path) {
                return directory
            }
            directory.deleteLastPathComponent()
        }
        return nil
    }

    @Test("Repository version files agree (release gate)")
    func repositoryVersionFilesAgree() throws {
        let root = try #require(Self.repositoryRoot(), "Couldn't find the repository root from \(#filePath)")
        let versionFile = try String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8)
        let xcconfig = try String(contentsOf: root.appendingPathComponent("Config/Version.xcconfig"), encoding: .utf8)

        #expect(SemanticVersion(versionFile) != nil, "VERSION must hold a semantic version, found “\(versionFile)”")
        let problems = VersionConsistency.problems(.init(versionFile: versionFile, xcconfig: xcconfig))
        #expect(problems.isEmpty, "Version mismatch: \(problems.joined(separator: "; "))")
    }

    @Test("This test bundle was built with the repository's version")
    func builtBundleAgrees() throws {
        let root = try #require(Self.repositoryRoot())
        let versionFile = try String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8)
        let xcconfig = try String(contentsOf: root.appendingPathComponent("Config/Version.xcconfig"), encoding: .utf8)
        let bundle = Bundle(for: TestBundleToken.self)
        let marketing = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let problems = VersionConsistency.problems(.init(versionFile: versionFile, xcconfig: xcconfig,
                                                         bundleMarketing: marketing, bundleBuild: build))
        #expect(problems.isEmpty, "Version mismatch: \(problems.joined(separator: "; "))")
    }
}
