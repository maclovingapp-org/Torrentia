import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Security inspection of torrent metadata")
struct SecurityInspectorTests {
    private func inspect(_ paths: [String], attributes: FileAttributes = []) -> SecurityReport {
        SecurityInspector.inspect(files: paths.enumerated().map { Sample.file($1, index: $0, attributes: attributes) })
    }

    private func finding(_ kind: SecurityFinding.Kind, in report: SecurityReport) -> SecurityFinding? {
        report.findings.first { $0.kind == kind }
    }

    private func kinds(_ report: SecurityReport) -> Set<SecurityFinding.Kind> { Set(report.findings.map(\.kind)) }

    // MARK: Executable content

    @Test("An app bundle counts once, at the bundle")
    func appBundle() throws {
        let report = inspect([
            "Game.app/Contents/MacOS/Game",
            "Game.app/Contents/Info.plist",
            "Game.app/Contents/Resources/run.sh",
            "Game.app/Contents/Resources/icon.png",
            "Extras/Tool.app/Contents/MacOS/Tool",
        ])
        let executable = try #require(finding(.executable, in: report))
        #expect(executable.affectedCount == 2)
        #expect(executable.paths == ["game.app", "tool.app"])
        #expect(executable.severity == .warning)
        // Scripts inside a bundle are covered by the bundle finding.
        #expect(finding(.script, in: report) == nil)
    }

    @Test("Risky extensions map to the right finding", arguments: [
        ("tool.command", SecurityFinding.Kind.executable),
        ("lib.dylib", .executable),
        ("install.sh", .script),
        ("helper.PY", .script),
        ("Automation.scpt", .script),
        ("Setup.pkg", .installer),
        ("Bundle.mpkg", .installer),
        ("setup.exe", .windowsExecutable),
        ("run.bat", .windowsExecutable),
        ("shortcut.lnk", .windowsExecutable),
        ("image.dmg", .diskImage),
        ("disc.iso", .diskImage),
    ])
    func riskyExtensions(path: String, kind: SecurityFinding.Kind) throws {
        let expectedSeverity: SecurityFinding.Severity = [.windowsExecutable, .diskImage].contains(kind) ? .caution : .warning
        let report = inspect(["Folder/\(path)"])
        let found = try #require(finding(kind, in: report))
        #expect(found.severity == expectedSeverity)
        #expect(found.affectedCount == 1)
        #expect(found.paths == ["Folder/\(path)"])
    }

    @Test("Harmless content produces no findings", arguments: [
        ["Movie (2024)/Movie.mkv", "Movie (2024)/Subs/en.srt"],
        ["Album/01 - Intro.flac", "Album/cover.jpg", "Album/archive.tar.gz"],
        ["README", "docs/manual.pdf"],
    ])
    func harmless(paths: [String]) {
        let report = inspect(paths)
        #expect(report.findings.isEmpty)
        #expect(report.highestSeverity == nil)
        #expect(!report.hasWarnings)
        #expect(report.inspectedFileCount == paths.count)
    }

    // MARK: Disguises

    @Test("Double extensions hiding an executable are critical", arguments: [
        "movie.mp4.exe", "Holiday Photos.jpg.scr", "report.pdf.app", "song.mp3.sh", "invoice.docx.pkg",
    ])
    func doubleExtension(name: String) throws {
        let report = inspect([name])
        let found = try #require(finding(.doubleExtension, in: report))
        #expect(found.severity == .critical)
        #expect(report.hasWarnings)
    }

    @Test("Legitimate double extensions are not flagged", arguments: ["backup.tar.gz", "notes.txt.bak", "setup.exe.zip", "clip.mp4.part"])
    func legitimateDoubleExtension(name: String) {
        #expect(finding(.doubleExtension, in: inspect([name])) == nil)
    }

    @Test("Padding spaces before an extension are flagged")
    func spacesTrick() {
        #expect(finding(.doubleExtension, in: inspect(["movie.mp4          .exe"])) != nil)
        // Even without an innocent-looking extension in front.
        #expect(finding(.doubleExtension, in: inspect(["Document          .scr"])) != nil)
        #expect(finding(.doubleExtension, in: inspect(["Document  .scr"])) == nil)
    }

    @Test("Right-to-left overrides are critical and removed from the displayed path")
    func bidiOverride() throws {
        let report = inspect(["Invoice\u{202E}fdp.exe"])
        let found = try #require(finding(.bidiOverride, in: report))
        #expect(found.severity == .critical)
        #expect(found.paths == ["Invoicefdp.exe"])
        #expect(finding(.windowsExecutable, in: report) != nil)
    }

    @Test("Zero-width characters count as confusable")
    func zeroWidth() throws {
        let found = try #require(finding(.confusableCharacters, in: inspect(["pay\u{200B}pal.pdf"])))
        #expect(found.severity == .warning)
        #expect(found.paths == ["paypal.pdf"])
    }

    @Test("Mixed Latin and Cyrillic/Greek letters in a word are confusable")
    func mixedScripts() {
        #expect(finding(.confusableCharacters, in: inspect(["p\u{0430}ypal.pdf"])) != nil)       // Cyrillic а
        #expect(finding(.confusableCharacters, in: inspect(["Docs/\u{03BF}ffice.txt"])) != nil)  // Greek ο
        #expect(finding(.confusableCharacters, in: inspect(["Музыка/песня.mp3"])) == nil)       // all Cyrillic
        #expect(finding(.confusableCharacters, in: inspect(["Ελληνικά/file.txt"])) == nil)      // separate words
    }

    @Test("hasMixedScripts works per word", arguments: [
        ("paypal", false), ("p\u{0430}ypal", true), ("привет", false), ("hello мир", false),
        ("\u{03B1}lpha", true), ("日本語abc", false), ("", false), ("123-456", false),
    ])
    func hasMixedScripts(text: String, expected: Bool) {
        #expect(SecurityInspector.hasMixedScripts(text) == expected)
    }

    // MARK: Attributes and structure

    @Test("Hidden files by name or attribute are informational")
    func hiddenFiles() throws {
        let report = SecurityInspector.inspect(files: [
            Sample.file(".DS_Store", index: 0),
            Sample.file("visible.txt", index: 1, attributes: .hidden),
            Sample.file("normal.txt", index: 2),
        ])
        let found = try #require(finding(.hiddenFile, in: report))
        #expect(found.severity == .info)
        #expect(found.affectedCount == 2)
        #expect(!report.hasWarnings)
    }

    @Test("Symlink and executable attributes are reported")
    func attributes() throws {
        let report = SecurityInspector.inspect(files: [
            Sample.file("link", index: 0, attributes: .symlink),
            Sample.file("bin/tool", index: 1, attributes: .executable),
        ])
        #expect(try #require(finding(.symlink, in: report)).severity == .warning)
        #expect(try #require(finding(.executableAttribute, in: report)).severity == .caution)
    }

    @Test("Absolute and traversing paths are critical")
    func pathAttacks() throws {
        let report = inspect(["/etc/passwd", "../../.ssh/authorized_keys", "C:\\Windows\\System32\\evil.dll"])
        let absolute = try #require(finding(.absolutePath, in: report))
        #expect(absolute.severity == .critical)
        #expect(absolute.affectedCount == 2)
        #expect(absolute.paths.contains("etc/passwd"))
        let traversal = try #require(finding(.pathTraversal, in: report))
        #expect(traversal.severity == .critical)
        #expect(traversal.paths == [".ssh/authorized_keys"])
        #expect(report.highestSeverity == .critical)
    }

    @Test("Names needing cleanup are a caution", arguments: ["file:name.txt", "CON.txt", "bad\u{0007}name", "trailing. "])
    func unsafeNames(name: String) throws {
        let found = try #require(finding(.unsafeName, in: inspect([name])))
        #expect(found.severity == .caution)
    }

    @Test("File count thresholds: 5,000 is a caution, 50,000 a warning")
    func fileCounts() throws {
        func report(_ count: Int) -> SecurityReport {
            SecurityInspector.inspect(files: (0..<count).map { Sample.file("f\($0).txt", index: $0) })
        }
        #expect(finding(.excessiveFileCount, in: report(4_999)) == nil)
        let caution = try #require(finding(.excessiveFileCount, in: report(5_000)))
        #expect(caution.severity == .caution)
        #expect(caution.affectedCount == 5_000)
        let warning = try #require(finding(.excessiveFileCount, in: report(50_000)))
        #expect(warning.severity == .warning)
    }

    @Test("Pad files are ignored entirely")
    func padFiles() {
        var files = (0..<4_999).map { Sample.file("f\($0)", index: $0) }
        files += (0..<10).map { Sample.file(".pad/\($0).exe", index: 5_000 + $0, attributes: .padFile) }
        let report = SecurityInspector.inspect(files: files)
        #expect(report.inspectedFileCount == 4_999)
        #expect(report.findings.isEmpty)
    }

    @Test("Deep nesting beyond 24 levels is a caution")
    func deepNesting() throws {
        func path(depth: Int) -> String { (Array(repeating: "d", count: depth - 1) + ["file.txt"]).joined(separator: "/") }
        #expect(finding(.deepNesting, in: inspect([path(depth: 24)])) == nil)
        let found = try #require(finding(.deepNesting, in: inspect([path(depth: 25)])))
        #expect(found.severity == .caution)
        #expect(found.affectedCount == 25)
    }

    @Test("Existing files at the destination are reported")
    func destinationConflicts() throws {
        let report = SecurityInspector.inspect(files: [Sample.file("a.txt")], existingRelativePaths: ["a.txt"])
        let found = try #require(finding(.destinationConflict, in: report))
        #expect(found.severity == .caution)
        #expect(found.paths == ["a.txt"])
    }

    @Test("Malformed metadata is critical and carries the reason")
    func malformed() throws {
        let report = SecurityInspector.inspect(files: [], malformedReason: "Piece hashes are truncated")
        let found = try #require(finding(.malformedMetadata, in: report))
        #expect(found.severity == .critical)
        #expect(found.detail == "Piece hashes are truncated")
        #expect(report.inspectedFileCount == 0)
    }

    @Test("Affected paths are de-duplicated and capped at 25")
    func pathSampling() throws {
        let files = (0..<30).map { Sample.file("s\($0).sh", index: $0) } + [Sample.file("s0.sh", index: 99)]
        let found = try #require(finding(.script, in: SecurityInspector.inspect(files: files)))
        #expect(found.affectedCount == 30)
        #expect(found.paths.count == 25)
        #expect(found.paths.first == "s0.sh")
    }

    // MARK: Report

    @Test("Findings are sorted by severity, then title")
    func sorting() {
        let report = SecurityInspector.inspect(files: [
            Sample.file(".hidden", index: 0),
            Sample.file("setup.exe", index: 1),
            Sample.file("image.dmg", index: 2),
            Sample.file("run.sh", index: 3),
            Sample.file("Tool.app/Contents/MacOS/Tool", index: 4),
            Sample.file("../escape.txt", index: 5),
            Sample.file("movie.mp4.exe", index: 6),
        ], malformedReason: "bad")
        let severities = report.findings.map(\.severity)
        #expect(severities == severities.sorted(by: >))
        for (lhs, rhs) in zip(report.findings, report.findings.dropFirst()) where lhs.severity == rhs.severity {
            #expect(lhs.title <= rhs.title)
        }
        #expect(report.findings.first?.severity == .critical)
        #expect(report.findings.last?.kind == .hiddenFile)
        #expect(Set(report.findings.map(\.id)).count == report.findings.count)
    }

    @Test("The disclaimer never calls content safe")
    func disclaimer() {
        let text = SecurityReport.disclaimer.lowercased()
        #expect(!text.isEmpty)
        #expect(!text.contains("safe"))
        #expect(text.contains("trust"))
    }

    @Test("Every severity has a label and symbol; severities are ordered")
    func severities() {
        #expect(SecurityFinding.Severity.allCases.sorted() == [.info, .caution, .warning, .critical])
        for severity in SecurityFinding.Severity.allCases {
            #expect(!severity.label.isEmpty && !severity.symbolName.isEmpty)
        }
    }
}
