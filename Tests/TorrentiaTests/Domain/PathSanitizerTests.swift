import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Path sanitising for untrusted torrent paths")
struct PathSanitizerTests {
    // MARK: Traversal and absolute paths

    @Test("Traversal components are dropped", arguments: [
        ("../../etc/passwd", "etc/passwd"),
        ("a/../../b", "a/b"),
        ("..\\..\\Windows\\system.ini", "Windows/system.ini"),
        ("./../x", "x"),
        ("a/./b/..", "a/b"),
    ])
    func traversal(raw: String, expected: String) {
        let result = PathSanitizer.sanitize(raw)
        #expect(result.path == expected)
        #expect(result.issues.contains(.traversal))
        #expect(!result.components.contains(".."))
    }

    @Test("Absolute paths are made relative", arguments: [
        ("/abs/path", "abs/path"),
        ("\\\\server\\share\\f", "server/share/f"),
        ("~/x", "~/x"),
        ("C:\\Windows\\x", "C_/Windows/x"),
        ("d:/data/file", "d_/data/file"),
    ])
    func absolute(raw: String, expected: String) {
        let result = PathSanitizer.sanitize(raw)
        #expect(result.issues.contains(.absolutePath))
        #expect(result.path == expected)
        #expect(!result.path.hasPrefix("/"))
    }

    @Test("Ordinary relative paths pass through untouched")
    func clean() {
        let result = PathSanitizer.sanitize("Season 1/Episode 01.mkv")
        #expect(result.path == "Season 1/Episode 01.mkv")
        #expect(result.issues.isEmpty)
        #expect(PathSanitizer.sanitize("a//b").issues.isEmpty)   // empty separators are skipped quietly
    }

    @Test("Backslashes are treated as separators")
    func backslashes() {
        let result = PathSanitizer.sanitize("dir\\sub\\file.txt")
        #expect(result.components == ["dir", "sub", "file.txt"])
    }

    // MARK: Characters

    @Test("Control characters become underscores", arguments: [
        "\u{0000}", "\u{0001}", "\u{0009}", "\u{000A}", "\u{001B}", "\u{001F}", "\u{007F}", "\u{0080}", "\u{0085}", "\u{009F}",
    ])
    func controlCharacters(control: String) {
        let result = PathSanitizer.sanitize("a\(control)b.txt")
        #expect(result.path == "a_b.txt")
        #expect(result.issues == [.controlCharacters])
    }

    @Test("Characters just outside the control ranges are kept", arguments: ["\u{0020}", "\u{007E}", "\u{00A0}"])
    func nonControl(character: String) {
        let result = PathSanitizer.sanitize("a\(character)b")
        #expect(!result.issues.contains(.controlCharacters))
        #expect(result.path == "a\(character)b")
    }

    @Test("Colons are replaced so Finder can't show a fake hierarchy")
    func colon() {
        let result = PathSanitizer.sanitize("Movie: The Sequel.mkv")
        #expect(result.path == "Movie_ The Sequel.mkv")
        #expect(result.issues == [.invalidCharacters])
    }

    @Test("Bidirectional overrides and invisible characters are removed")
    func bidiAndInvisible() {
        let bidi = PathSanitizer.sanitize("invoice\u{202E}fdp.exe")
        #expect(bidi.path == "invoicefdp.exe")
        #expect(bidi.issues == [.bidirectionalOverride])

        let invisible = PathSanitizer.sanitize("pay\u{200B}pal\u{FEFF}.pdf")
        #expect(invisible.path == "paypal.pdf")
        #expect(invisible.issues == [.invisibleCharacters])
    }

    @Test("Trailing dots and spaces are trimmed")
    func trailing() {
        let result = PathSanitizer.sanitize("folder. . /name.txt  ")
        #expect(result.path == "folder/name.txt")
        #expect(result.issues == [.trailingDotOrSpace])
    }

    @Test("Hidden components are reported but kept")
    func hidden() {
        let result = PathSanitizer.sanitize(".config/.secret")
        #expect(result.path == ".config/.secret")
        #expect(result.issues == [.hiddenComponent])
    }

    @Test("Components that sanitise to nothing are dropped")
    func emptiedComponents() {
        let result = PathSanitizer.sanitize("a/.../\u{202E}/b")
        #expect(result.path == "a/b")
        #expect(result.issues.contains(.emptyComponent))
    }

    // MARK: Reserved names

    @Test("Windows reserved names are prefixed", arguments: [
        ("CON", "_CON"), ("nul.txt", "_nul.txt"), ("Com1.log", "_Com1.log"), ("lpt9", "_lpt9"), ("aux.", "_aux"),
    ])
    func reserved(raw: String, expected: String) {
        let result = PathSanitizer.sanitize("dir/\(raw)")
        #expect(result.components.last == expected)
        #expect(result.issues.contains(.reservedName))
    }

    @Test("Names that merely contain reserved words are fine", arguments: ["console.txt", "CONFIG", "com10", "nullable.swift", "con.tar.gz"])
    func notReserved(name: String) {
        #expect(!PathSanitizer.sanitize(name).issues.contains(.reservedName))
    }

    // MARK: Lengths and depth

    @Test("Over-long components are truncated to 255 bytes keeping the extension")
    func longComponent() throws {
        let name = String(repeating: "a", count: 300) + ".mkv"
        let result = PathSanitizer.sanitize(name)
        let component = try #require(result.components.first)
        #expect(component.utf8.count == 255)
        #expect(component.hasSuffix(".mkv"))
        #expect(result.issues == [.componentTooLong])
    }

    @Test("Truncation respects multibyte UTF-8 boundaries")
    func longMultibyte() throws {
        for unit in ["é", "日", "😀"] {
            let result = PathSanitizer.sanitize(String(repeating: unit, count: 200) + ".txt")
            let component = try #require(result.components.first)
            #expect(component.utf8.count <= 255)
            #expect(component.utf8.count > 200)
            #expect(component.hasSuffix(".txt"))
            #expect(component.dropLast(4).allSatisfy { String($0) == unit })
        }
    }

    @Test("Absurdly long extensions are not preserved")
    func longExtension() throws {
        let name = String(repeating: "b", count: 250) + "." + String(repeating: "x", count: 40)
        let component = try #require(PathSanitizer.sanitize(name).components.first)
        #expect(component.utf8.count == 255)
        #expect(component.hasPrefix(String(repeating: "b", count: 250)))
    }

    @Test("A component of exactly 255 bytes is untouched")
    func exactLimit() {
        let name = String(repeating: "c", count: 251) + ".txt"
        let result = PathSanitizer.sanitize(name)
        #expect(result.path == name)
        #expect(result.issues.isEmpty)
    }

    @Test("Depth is capped at 64 components")
    func depth() {
        let deep = PathSanitizer.sanitize(Array(repeating: "d", count: 70).joined(separator: "/"))
        #expect(deep.components.count == PathSanitizer.maximumDepth)
        #expect(deep.issues.contains(.tooDeep))

        let limit = PathSanitizer.sanitize(Array(repeating: "d", count: 64).joined(separator: "/"))
        #expect(limit.components.count == 64)
        #expect(!limit.issues.contains(.tooDeep))
    }

    @Test("An empty result becomes a single underscore", arguments: ["", "/", "..", "../..", ".", "./.", "\u{200B}", " . "])
    func emptyResult(raw: String) {
        #expect(PathSanitizer.sanitize(raw).components == ["_"])
    }

    @Test("Names are normalised to NFC")
    func nfc() {
        let decomposed = "Cafe\u{0301}.txt"
        let result = PathSanitizer.sanitize(decomposed)
        #expect(Array(result.path.unicodeScalars) == Array("Caf\u{00E9}.txt".unicodeScalars))
    }

    @Test("Sanitised output is idempotent", arguments: [
        "../../etc/passwd", "C:\\Windows\\x", "CON", "a\u{0000}b", "name. ", String(repeating: "z", count: 400),
    ])
    func idempotent(raw: String) {
        let once = PathSanitizer.sanitize(raw).path
        let twice = PathSanitizer.sanitize(once)
        #expect(twice.path == once)
    }

    // MARK: Containment

    @Test("Containment checks resolve '..' against the root")
    func containment() {
        let tmp = TemporaryDirectory()
        defer { tmp.remove() }
        let root = tmp.child("dl")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        #expect(PathSanitizer.isContained("a/b.txt", in: root))
        #expect(PathSanitizer.isContained("", in: root))
        #expect(PathSanitizer.isContained("a/../b", in: root))
        #expect(PathSanitizer.isContained("/etc/passwd", in: root))          // appended, not absolute
        #expect(!PathSanitizer.isContained("..", in: root))
        #expect(!PathSanitizer.isContained("../x", in: root))
        #expect(!PathSanitizer.isContained("a/../../x", in: root))
        #expect(!PathSanitizer.isContained("./../x", in: root))
        #expect(!PathSanitizer.isContained("a/b/../../../x", in: root))
        // A sibling that shares the root's name as a prefix is outside.
        #expect(!PathSanitizer.isContained("../dl-evil/x", in: root))
        #expect(!PathSanitizer.isContained("../dl2", in: root))
    }

    @Test("Containment works when the root is reached through a symlink")
    func symlinkedRoot() throws {
        let tmp = TemporaryDirectory()
        defer { tmp.remove() }
        let real = tmp.child("real")
        let link = tmp.child("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        #expect(PathSanitizer.isContained("a/b", in: link))
        #expect(PathSanitizer.isContained("a/b", in: real))
        #expect(!PathSanitizer.isContained("../real-sibling", in: link))
        #expect(!PathSanitizer.isContained("../../x", in: link))
    }

    @Test("Containment works for roots spelled with /private")
    func privateRoot() throws {
        let tmp = TemporaryDirectory()
        defer { tmp.remove() }
        let canonical = URL(fileURLWithPath: try #require(realpath(tmp.url.path, nil).map { p in
            defer { free(p) }
            return String(cString: p)
        }))
        #expect(PathSanitizer.isContained("a/b", in: canonical))
        #expect(!PathSanitizer.isContained("../outside", in: canonical))
    }

    @Test("Sanitised paths are always contained", arguments: [
        "../../etc/passwd", "/abs/path", "a/../../b", "..\\..\\x", "~/x", "C:\\Windows\\x", "....//....//etc",
    ])
    func sanitisedPathsAreContained(raw: String) {
        let root = URL(fileURLWithPath: "/Volumes/Downloads/Torrent")
        #expect(PathSanitizer.isContained(PathSanitizer.sanitize(raw).path, in: root))
    }
}
