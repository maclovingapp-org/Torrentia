import AppKit
import Foundation
import Observation
import Sparkle

/// Sparkle 2 updates from Macloving's feed for Torrentia.
///
/// `TORRENTIA_UPDATE_FEED_URL` (HTTPS) and `TORRENTIA_UPDATE_PUBLIC_ED_KEY` come from the build
/// configuration (see Docs/Updates.md). Without both, the updater stays dormant and the Updates
/// settings say so plainly. Each update is verified with its EdDSA signature; stable and beta
/// channels come from the appcast.
@MainActor @Observable
final class UpdateController: NSObject, SPUUpdaterDelegate {
    enum Status: Equatable {
        case notConfigured(String)
        case idle
        case checking
        case failed(String)
    }

    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private var updater: SPUUpdater?
    /// Torrentia's own update interface (Pulse modals instead of Sparkle's windows).
    let driver = PulseUpdateDriver()
    private(set) var status: Status = .notConfigured("")
    private(set) var lastCheck: Date?
    /// Observable copy of Sparkle's flag, so the menu item and Settings button enable themselves
    /// once the updater starts (Sparkle's own property isn't visible to SwiftUI).
    private(set) var canCheck = false
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?

    init(app: AppModel) {
        self.app = app
        super.init()
    }

    /// Feed URL from the build configuration; nil unless a real HTTPS feed and public key exist.
    static func configuredFeed(bundle: Bundle = .main) -> URL? {
        guard let raw = bundle.object(forInfoDictionaryKey: "TorrentiaUpdateFeedURL") as? String,
              let url = URL(string: raw.trimmingCharacters(in: .whitespaces)), url.scheme == "https",
              let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String, !key.isEmpty else { return nil }
        return url
    }

    func configure() {
        guard !app.environment.isUITesting else {
            status = .notConfigured(String(localized: "Updates are disabled while UI tests run."))
            return
        }
        guard Self.configuredFeed() != nil else {
            status = .notConfigured(String(localized: "This build has no update feed. Updates will be available once Torrentia is distributed with a signed feed."))
            updater = nil
            return
        }
        if updater == nil {
            driver.automaticChecks = { [unowned app] in app.settings.automaticallyCheckForUpdates }
            driver.bringForward = { [unowned app] in
                NSApp.activate()
                app.openWindowAction?(WindowID.main)
            }
            let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
            do {
                try updater.start()
                self.updater = updater
                canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                    let value = updater.canCheckForUpdates
                    Task { @MainActor in self?.canCheck = value }
                }
            } catch {
                status = .failed(error.localizedDescription)
                return
            }
        }
        updater?.automaticallyChecksForUpdates = app.settings.automaticallyCheckForUpdates
        status = .idle
    }

    func checkForUpdates() {
        guard let updater else { return }
        lastCheck = Date()
        status = .idle   // clear an earlier failure; a new one is reported if this check fails too
        updater.checkForUpdates()
    }

    // MARK: SPUUpdaterDelegate

    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        MainActor.assumeIsolated { Self.configuredFeed()?.absoluteString }
    }

    nonisolated func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        MainActor.assumeIsolated { app.settings.updateChannel == .beta ? ["beta"] : [] }
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in self.status = .failed(message) }
    }

    /// Postpones Sparkle's relaunch until resume data and state are flushed.
    nonisolated func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                             untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        nonisolated(unsafe) let handler = installHandler
        Task { @MainActor in
            await self.app.prepareForTermination()
            handler()
        }
        return true
    }
}
