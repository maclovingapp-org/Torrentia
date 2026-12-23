import AppKit
import SwiftUI
import TorrentiaDomain

/// AppKit integration SwiftUI doesn't cover: opening files and magnet links from Finder,
/// the Dock and Services; the Dock menu; keeping transfers alive after the last window
/// closes; and a bounded, graceful shutdown that flushes resume data.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let model = AppModel()
    private var terminating = false
    private var shutdownComplete = false
    private var sigtermSource: DispatchSourceSignal?

    var model: AppModel { Self.model }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Pulse.registerFonts()
        // Torrentia is dark only (owner decision, 2026-11-13).
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.log.notice("applicationDidFinishLaunching")
        // Owner review: `--onboarding-snapshots <dir>` writes every onboarding page.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--onboarding-snapshots"), i + 1 < args.count {
            let directory = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                do {
                    let files = try TorrentiaOnboarding.writeSnapshots(app: self.model, to: directory)
                    AppModel.log.notice("onboarding snapshots: \(files.count, privacy: .public)")
                } catch {
                    AppModel.log.error("onboarding snapshots failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        NSApp.servicesProvider = self
        // SIGTERM (e.g. from script/build_and_run.sh) quits gracefully so resume data is flushed.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            AppModel.log.notice("SIGTERM received; quitting gracefully")
            self?.endSheetsAndTerminate()
        }
        source.resume()
        sigtermSource = source
        model.notifications.activate()
        Task { await model.start() }
        // Window restoration can bring back a saved state with no windows; never launch windowless.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, !NSApp.windows.contains(where: { $0.identifier?.rawValue.hasPrefix(WindowID.main) == true && $0.isVisible }) else { return }
            AppModel.log.notice("No main window after launch; opening one")
            self.showMainWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !model.settings.keepRunningInBackground
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        let others = urls.filter { !$0.isFileURL }
        if !files.isEmpty { model.add.open(fileURLs: files, origin: .finder) }
        for url in others { model.add.open(text: url.absoluteString, origin: .finder) }
        showMainWindow()
    }

    /// Quitting cancels the first request, flushes resume data and state asynchronously on
    /// the main actor (AppKit's "terminate later" modal run loop would starve it), then quits
    /// for real. A watchdog guarantees quitting never takes more than ~9 s.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if shutdownComplete { return .terminateNow }
        guard !terminating else { return .terminateCancel }
        if !model.isQuitting, !confirmQuitWithActiveTransfers() { return .terminateCancel }
        AppModel.log.notice("applicationShouldTerminate: flushing state first")
        terminating = true
        let watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(9))
            guard let self, !self.shutdownComplete else { return }
            AppModel.log.notice("Shutdown watchdog fired")
            self.shutdownComplete = true
            NSApp.terminate(nil)
        }
        Task { [weak self] in
            await self?.model.prepareForTermination()
            AppModel.log.notice("Shutdown complete")
            watchdog.cancel()
            self?.shutdownComplete = true
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.dockTile.clearFinished()
    }

    /// Asks before quitting while torrents are downloading or uploading, unless turned off.
    /// Returns whether to go on quitting.
    private func confirmQuitWithActiveTransfers() -> Bool {
        guard model.settings.confirmQuitWithActiveTransfers, !model.environment.isUITesting else { return true }
        let active = model.store.rows.values.filter { !$0.snapshot.isPaused && ($0.snapshot.downloadRate > 0 || $0.snapshot.uploadRate > 0) }.count
        guard active > 0 else { return true }
        let alert = NSAlert()
        alert.messageText = active == 1 ? String(localized: "Quit while 1 torrent is transferring?")
                                        : String(localized: "Quit while \(active) torrents are transferring?")
        alert.informativeText = String(localized: "They’ll pick up where they left off the next time you open Torrentia.")
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don’t ask again")
        let quit = alert.runModal() == .alertFirstButtonReturn
        if quit, alert.suppressionButton?.state == .on { model.settings.confirmQuitWithActiveTransfers = false }
        return quit
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let down = TransferFormat.speed(model.session.payloadDownloadRate, zeroAsDash: false)
        let up = TransferFormat.speed(model.session.payloadUploadRate, zeroAsDash: false)
        let status = NSMenuItem(title: String(localized: "↓ \(down)   ↑ \(up)"), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Start All"), action: #selector(startAll), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Pause All"), action: #selector(pauseAll), keyEquivalent: "").target = self
        let alt = NSMenuItem(title: String(localized: "Alternative Speeds"), action: #selector(toggleAlternative), keyEquivalent: "")
        alt.state = model.settings.engine.alternativeSpeedsEnabled ? .on : .off
        alt.target = self
        menu.addItem(alt)
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Add Magnet Link…"), action: #selector(addMagnet), keyEquivalent: "").target = self
        return menu
    }

    /// AppKit won't terminate while a sheet is attached; close sheets first.
    private func endSheetsAndTerminate() {
        model.isQuitting = true
        model.showOnboarding = false
        model.presentedSheet = nil
        model.removalRequest = nil
        for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }

    @objc private func startAll() { model.startAll() }
    @objc private func pauseAll() { model.pauseAll() }
    @objc private func toggleAlternative() { model.toggleAlternativeSpeeds() }
    @objc private func addMagnet() {
        showMainWindow()
        model.presentedSheet = .addMagnet
    }

    /// Services menu: "Open Magnet Link in Torrentia" on selected text or URLs.
    @objc func openMagnetService(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let text = pasteboard.string(forType: .string) ?? (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first?.absoluteString ?? ""
        guard !TorrentInput.extractAll(from: text).isEmpty else {
            error.pointee = String(localized: "The selection doesn’t contain a magnet link or torrent URL.") as NSString
            return
        }
        model.add.open(text: text, origin: .user)
        showMainWindow()
    }

    func showMainWindow() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(WindowID.main) == true && $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        } else if let open = model.openWindowAction {
            open(WindowID.main)
        } else if let item = Self.findMenuItem(titled: WindowMenuItems.mainWindowTitle, in: NSApp.mainMenu),
                  let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        }
    }

    private static func findMenuItem(titled title: String, in menu: NSMenu?) -> NSMenuItem? {
        guard let menu else { return nil }
        for item in menu.items {
            if item.title == title { return item }
            if let found = findMenuItem(titled: title, in: item.submenu) { return found }
        }
        return nil
    }
}
