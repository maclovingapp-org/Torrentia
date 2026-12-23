import CryptoKit
import Foundation
import Sparkle
import Testing

/// Exercises Sparkle 2 against a local appcast: discovery of a newer, EdDSA-signed release,
/// channel filtering (beta hidden unless allowed), and "no update" when current. Installation
/// is not exercised: it needs a Developer ID-signed app, which this local build doesn't have.
@Suite("Sparkle local appcast", .serialized)
@MainActor
struct SparkleAppcastTests {

    final class Driver: NSObject, SPUUserDriver {
        var found: SUAppcastItem?
        var notFound = false
        var error: Error?
        var done = false

        func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
            reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
        }
        func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
        func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
            found = appcastItem; done = true
            reply(.dismiss)
        }
        func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
        func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
        func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
            notFound = true; done = true
            acknowledgement()
        }
        func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
            self.error = error; done = true
            acknowledgement()
        }
        func showDownloadInitiated(cancellation: @escaping () -> Void) {}
        func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
        func showDownloadDidReceiveData(ofLength length: UInt64) {}
        func showDownloadDidStartExtractingUpdate() {}
        func showExtractionReceivedProgress(_ progress: Double) {}
        func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { reply(.dismiss) }
        func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {}
        func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }
        func showUpdateInFocus() {}
        func dismissUpdateInstallation() {}
    }

    final class Delegate: NSObject, SPUUpdaterDelegate {
        let feed: String
        let channels: Set<String>
        init(feed: String, channels: Set<String>) { self.feed = feed; self.channels = channels }
        func feedURLString(for updater: SPUUpdater) -> String? { feed }
        func allowedChannels(for updater: SPUUpdater) -> Set<String> { channels }
    }

    struct Fixture {
        let server: LocalHTTPServer
        let hostBundle: Bundle
        let root: URL
    }

    /// A minimal host app bundle at version 1.0.0 (build 1) with a fresh Ed25519 public key.
    static func makeFixture(currentBuild: String = "1") throws -> (Fixture, Curve25519.Signing.PrivateKey) {
        let key = Curve25519.Signing.PrivateKey()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sparkle-\(UUID().uuidString.prefix(6))")
        let app = root.appendingPathComponent("TorrentiaTestHost.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.macloving.torrentia.sparkle-test-host",
            "CFBundleName": "TorrentiaTestHost",
            "CFBundleExecutable": "TorrentiaTestHost",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": currentBuild,
            "SUPublicEDKey": key.publicKey.rawRepresentation.base64EncodedString(),
            "SUEnableAutomaticChecks": false,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: app.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: app.appendingPathComponent("MacOS/TorrentiaTestHost"))
        let bundle = try #require(Bundle(url: root.appendingPathComponent("TorrentiaTestHost.app")))
        return (Fixture(server: try LocalHTTPServer(), hostBundle: bundle, root: root), key)
    }

    static func appcast(server: LocalHTTPServer, archive: Data, signature: String) -> Data {
        let url = "\(server.baseURL)/Torrentia-1.1.0.zip"
        return Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
              <channel>
                <title>Torrentia (local test feed)</title>
                <item>
                  <title>Torrentia 1.2.0 beta</title>
                  <sparkle:version>3</sparkle:version>
                  <sparkle:shortVersionString>1.2.0-beta.1</sparkle:shortVersionString>
                  <sparkle:channel>beta</sparkle:channel>
                  <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
                  <enclosure url="\(url)" length="\(archive.count)" type="application/octet-stream" sparkle:edSignature="\(signature)"/>
                </item>
                <item>
                  <title>Torrentia 1.1.0</title>
                  <sparkle:version>2</sparkle:version>
                  <sparkle:shortVersionString>1.1.0</sparkle:shortVersionString>
                  <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
                  <sparkle:phasedRolloutInterval>86400</sparkle:phasedRolloutInterval>
                  <enclosure url="\(url)" length="\(archive.count)" type="application/octet-stream" sparkle:edSignature="\(signature)"/>
                </item>
              </channel>
            </rss>
            """.utf8)
    }

    static func runCheck(_ fixture: Fixture, channels: Set<String>) async throws -> Driver {
        let driver = Driver()
        let delegate = Delegate(feed: "\(fixture.server.baseURL)/appcast.xml", channels: channels)
        let updater = SPUUpdater(hostBundle: fixture.hostBundle, applicationBundle: fixture.hostBundle, userDriver: driver, delegate: delegate)
        try updater.start()
        updater.checkForUpdates()
        let deadline = Date().addingTimeInterval(20)
        while !driver.done && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        withExtendedLifetime(delegate) {}
        return driver
    }

    @Test("A newer signed release in the local appcast is discovered; beta stays hidden")
    func discoversStableUpdate() async throws {
        let (fixture, key) = try Self.makeFixture()
        defer { fixture.server.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        let archive = Data((0..<4096).map { UInt8($0 % 251) })
        let signature = try key.signature(for: archive).base64EncodedString()
        fixture.server.serve("/Torrentia-1.1.0.zip", data: archive)
        fixture.server.serve("/appcast.xml", data: Self.appcast(server: fixture.server, archive: archive, signature: signature),
                             contentType: "application/rss+xml")
        let driver = try await Self.runCheck(fixture, channels: [])
        #expect(driver.error == nil, "updater error: \(String(describing: driver.error))")
        let item = try #require(driver.found)
        #expect(item.displayVersionString == "1.1.0")
        #expect(item.versionString == "2")
        #expect(item.channel == nil, "beta items are hidden on the stable channel")
        // The archive's EdDSA signature verifies with the host's public key.
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: key.publicKey.rawRepresentation)
        #expect(publicKey.isValidSignature(try #require(Data(base64Encoded: signature)), for: archive))
    }

    @Test("The beta channel offers the beta release")
    func betaChannel() async throws {
        let (fixture, key) = try Self.makeFixture()
        defer { fixture.server.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        let archive = Data(repeating: 7, count: 2048)
        let signature = try key.signature(for: archive).base64EncodedString()
        fixture.server.serve("/Torrentia-1.1.0.zip", data: archive)
        fixture.server.serve("/appcast.xml", data: Self.appcast(server: fixture.server, archive: archive, signature: signature))
        let driver = try await Self.runCheck(fixture, channels: ["beta"])
        #expect(driver.found?.displayVersionString == "1.2.0-beta.1")
    }

    @Test("An up-to-date app finds no update")
    func upToDate() async throws {
        let (fixture, key) = try Self.makeFixture(currentBuild: "5")
        defer { fixture.server.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        let archive = Data(repeating: 1, count: 1024)
        let signature = try key.signature(for: archive).base64EncodedString()
        fixture.server.serve("/appcast.xml", data: Self.appcast(server: fixture.server, archive: archive, signature: signature))
        let driver = try await Self.runCheck(fixture, channels: ["beta"])
        #expect(driver.found == nil)
        #expect(driver.error == nil)
        #expect(driver.notFound)
    }

    @Test("Build numbers compare numerically, as Sparkle requires for monotonically increasing builds")
    func versionComparison() {
        let comparator = SUStandardVersionComparator.default
        #expect(comparator.compareVersion("9", toVersion: "10") == .orderedAscending)
        #expect(comparator.compareVersion("1.0.0", toVersion: "1.0.1") == .orderedAscending)
        #expect(comparator.compareVersion("2", toVersion: "3") == .orderedAscending)
        // Pre-release suffixes don't order reliably, which is why the appcast compares the
        // integer build number (sparkle:version = CFBundleVersion), never the display version.
        #expect(comparator.compareVersion("1.2.0-beta.1", toVersion: "1.2.0") != .orderedDescending)
    }
}
