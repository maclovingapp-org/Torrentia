import AppKit
import MaclovingOnboarding
import SwiftUI
import TorrentiaDomain
import TorrentiaEngine
@preconcurrency import UserNotifications

/// Torrentia's first-run onboarding, built on the shared MaclovingOnboarding template with Pulse type and
/// colours (Torrentia overrides the shared SF rule. Nothing here is required: Skip (Esc) works
/// on every page and everything can be changed later in Settings. The template's own window isn't under
/// `.pulseWindow()`, so the custom pages apply the Pulse control styles themselves.
@MainActor
enum TorrentiaOnboarding {
    static let version = 1

    static func show(app: AppModel, onFinish: @escaping () -> Void) {
        MaclovingOnboarding.show(version: version, style: style, pages: { pages(app: app) }, onFinish: { _ in onFinish() })
    }

    @discardableResult
    static func writeSnapshots(app: AppModel, to directory: URL) throws -> [URL] {
        try MaclovingOnboarding.writeSnapshots(style: style, to: directory) { pages(app: app) }
    }

    static var style: OnboardingStyle {
        var style = OnboardingStyle()
        style.titleFont = Pulse.font(26, .regular, relativeTo: .title)
        style.messageFont = Pulse.font(14, .regular, relativeTo: .body)
        style.itemTitleFont = Pulse.font(13.5, .regular, relativeTo: .body)
        style.bodyFont = Pulse.body
        style.noteFont = Pulse.small
        style.keyFont = Pulse.mono(18, .medium, relativeTo: .title2)
        style.primaryText = Pulse.text
        style.secondaryText = Pulse.text2
        style.accent = Pulse.green
        style.groupBackground = Pulse.field
        style.separator = Pulse.line
        style.cornerRadius = 12
        style.background = AnyView(ZStack { Pulse.background; PulseStarfield() })
        style.primaryButton = OnboardingButtonStyle(PulseButtonStyle(kind: .primary))
        style.secondaryButton = OnboardingButtonStyle(PulseButtonStyle(kind: .ghost))
        style.colorScheme = .dark
        return style
    }

    @OnboardingBuilder
    static func pages(app: AppModel) -> [OnboardingPage] {
        OnboardingPage.welcome(
            title: String(localized: "A calm, fast BitTorrent client for your Mac"),
            message: String(localized: "Download and share files over BitTorrent with nothing in the way."),
            items: [
                OnboardingItem(symbol: "eye.slash", title: String(localized: "No ads, no sponsored search, no analytics, no tracking.")),
                OnboardingItem(symbol: "lock.shield", title: String(localized: "Runs in the App Sandbox. It only touches folders you choose.")),
                OnboardingItem(symbol: "checkmark.shield", title: String(localized: "Checks torrents for risky files before you add them.")),
            ]
        )
        OnboardingPage.custom(
            id: "folder",
            title: String(localized: "Choose where Torrentia saves downloads"),
            message: String(localized: "macOS keeps apps out of your folders until you choose one. You can change this later in Settings › Downloads.")
        ) {
            OnboardingFolderPage().pulseOnboardingPage(app)
        }
        OnboardingPage.custom(
            id: "network",
            title: String(localized: "Help peers reach you"),
            message: String(localized: "Torrentia works with outgoing connections alone. More peers can connect when your router forwards its port.")
        ) {
            OnboardingNetworkPage().pulseOnboardingPage(app)
        }
        OnboardingPage.custom(
            id: "notifications",
            title: String(localized: "Stay informed, quietly"),
            message: String(localized: "One notification when a download finishes or stops with an error. macOS asks for permission only when you turn one on.")
        ) {
            OnboardingNotificationsPage().pulseOnboardingPage(app)
        }
        OnboardingPage.done(
            title: String(localized: "You’re ready"),
            message: String(localized: "Torrentia starts with private, conservative defaults. Change any of them in Settings."),
            items: [
                OnboardingItem(symbol: "plus.circle", title: String(localized: "Add a torrent"),
                               detail: String(localized: "Open a .torrent file with ⌘O, add a magnet link from the File menu, or drag either onto the window.")),
                OnboardingItem(symbol: "questionmark.circle", title: String(localized: "Open this again"),
                               detail: String(localized: "Choose Welcome to Torrentia in the Help menu.")),
            ],
            finishTitle: String(localized: "Start Using Torrentia")
        )
    }
}

private extension View {
    /// Pulse fonts, colours and control styles for content shown in the template's window.
    func pulseOnboardingPage(_ app: AppModel) -> some View {
        self
            .font(Pulse.body)
            .foregroundStyle(Pulse.text)
            .tint(Pulse.green)
            .toggleStyle(.pulse)
            .buttonStyle(.pulse)
            .environment(app)
            .frame(maxWidth: 504, alignment: .leading)
    }
}

// MARK: - Shared pieces

/// The grouped box the custom pages sit in.
private struct OnboardingPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Pulse.card, in: shape)
            .overlay(shape.strokeBorder(Pulse.line2, lineWidth: 1))
            .clipShape(shape)
    }
}

private struct PanelDivider: View {
    var body: some View {
        Rectangle().fill(Pulse.line).frame(height: 1).padding(.horizontal, -16).padding(.vertical, 12)
    }
}

/// A coloured dot and a word: colour never carries the meaning alone.
private struct StatusWord: View {
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(text).font(Pulse.small).foregroundStyle(tint)
        }
    }
}

private struct SwitchLabel: View {
    let title: String
    var hint: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Pulse.body).foregroundStyle(Pulse.text)
            if let hint { Text(hint).font(Pulse.caption).foregroundStyle(Pulse.text3) }
        }
    }
}

// MARK: - Folder

private struct OnboardingFolderPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        OnboardingPanel {
            HStack(spacing: 12) {
                Image(systemName: app.isUsingFallbackFolder ? "folder" : "folder.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(app.isUsingFallbackFolder ? Pulse.text2 : Pulse.green)
                    .frame(width: 36, height: 36)
                    .background(Pulse.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.isUsingFallbackFolder ? String(localized: "No folder chosen yet")
                         : (app.downloadFolderPath.map { ($0 as NSString).lastPathComponent } ?? ""))
                        .font(Pulse.font(13.5))
                        .foregroundStyle(Pulse.text)
                    Text(app.isUsingFallbackFolder
                         ? String(localized: "Downloads go to Torrentia’s own folder until you choose one.")
                         : (app.downloadFolderPath ?? ""))
                        .font(Pulse.small)
                        .foregroundStyle(Pulse.text2)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 12)
                Button(app.isUsingFallbackFolder ? String(localized: "Choose Folder…") : String(localized: "Change…")) {
                    if let url = OpenPanels.chooseFolder(message: String(localized: "Choose where Torrentia saves downloads")) {
                        Task { await app.setDefaultDownloadFolder(url) }
                    }
                }
                .buttonStyle(PulseButtonStyle(kind: app.isUsingFallbackFolder ? .primary : .secondary))
                .accessibilityIdentifier("onboarding.chooseFolder")
            }
        }
    }
}

// MARK: - Port forwarding

private struct OnboardingNetworkPage: View {
    @Environment(AppModel.self) private var app
    @State private var result: NetworkDiagnostics.PortTestResult?
    @State private var testing = false

    var body: some View {
        @Bindable var app = app
        let listen = app.listenStatus
        let status = portStatus(listen)
        VStack(alignment: .leading, spacing: 12) {
            OnboardingPanel {
                Toggle(isOn: Binding(get: { app.settings.engine.enableUPnP && app.settings.engine.enableNATPMP },
                                     set: { app.settings.engine.enableUPnP = $0; app.settings.engine.enableNATPMP = $0 })) {
                    SwitchLabel(title: String(localized: "Ask my router to open the port automatically"), hint: String(localized: "UPnP and NAT-PMP"))
                }
                .accessibilityIdentifier("onboarding.portMapping")
                Toggle(isOn: $app.settings.engine.enableLSD) {
                    SwitchLabel(title: String(localized: "Find peers on this local network"), hint: String(localized: "Local Peer Discovery"))
                }
                .accessibilityIdentifier("onboarding.lsd")
                .padding(.top, 12)
                PanelDivider()
                HStack(spacing: 12) {
                    if listen.listenPort > 0 {
                        LCDText(text: String(listen.listenPort), size: 26)
                    } else {
                        Text(String(localized: "No port yet")).font(Pulse.body).foregroundStyle(Pulse.text2)
                    }
                    StatusWord(text: status.text, tint: status.tint)
                    Spacer(minLength: 8)
                    Button(testing ? String(localized: "Testing…") : String(localized: "Test Port")) {
                        testing = true
                        Task {
                            result = await NetworkDiagnostics.testPort(app.listenStatus, incomingObserved: app.session.hasIncomingConnections)
                            testing = false
                        }
                    }
                    .disabled(testing || listen.listenPort == 0)
                    .accessibilityIdentifier("onboarding.testPort")
                }
                .accessibilityElement(children: .combine)
            }
            Text(String(localized: "Either switch lets macOS ask for Local Network access. It only lets Torrentia talk to peers and your router, never to your files. If the firewall asks about incoming connections, allowing them is recommended."))
                .font(Pulse.small)
                .foregroundStyle(Pulse.text3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func portStatus(_ listen: ListenStatus) -> (text: String, tint: Color) {
        if testing { return (String(localized: "testing…"), Pulse.amber) }
        if let result {
            switch result.verdict {
            case .likelyReachable: return (String(localized: "peers can reach you"), Pulse.green)
            case .likelyUnreachable: return (String(localized: "incoming connections blocked"), Pulse.amber)
            case .unknown: return (String(localized: "not confirmed yet"), Pulse.text3)
            }
        }
        if listen.listenPort == 0 { return (String(localized: "starting…"), Pulse.text3) }
        if app.session.hasIncomingConnections { return (String(localized: "peers are connecting in"), Pulse.green) }
        let states = [listen.upnp, listen.natpmp]
        if states.contains(where: { if case .mapped = $0 { true } else { false } }) { return (String(localized: "port mapped"), Pulse.green) }
        if states.contains(.pending) { return (String(localized: "checking your router…"), Pulse.amber) }
        if states.contains(where: { if case .failed = $0 { true } else { false } }) { return (String(localized: "router didn’t answer"), Pulse.amber) }
        return (String(localized: "listening"), Pulse.text2)
    }
}

// MARK: - Notifications

private struct OnboardingNotificationsPage: View {
    @Environment(AppModel.self) private var app
    @State private var status: UNAuthorizationStatus = .notDetermined

    var body: some View {
        OnboardingPanel {
            Toggle(isOn: binding(\.notifyOnCompletion)) {
                SwitchLabel(title: String(localized: "Notify when downloads complete"))
            }
            .accessibilityIdentifier("onboarding.notifyComplete")
            Toggle(isOn: binding(\.notifyOnError)) {
                SwitchLabel(title: String(localized: "Notify about errors"))
            }
            .accessibilityIdentifier("onboarding.notifyErrors")
            .padding(.top, 12)
            PanelDivider()
            HStack(spacing: 12) {
                let word = permissionWord
                StatusWord(text: word.text, tint: word.tint)
                Spacer(minLength: 8)
                Button(String(localized: "Open Notification Settings")) { app.notifications.openSystemNotificationSettings() }
                    .accessibilityIdentifier("onboarding.notificationSettings")
            }
        }
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private var permissionWord: (text: String, tint: Color) {
        switch status {
        case .authorized, .provisional, .ephemeral: (String(localized: "Allowed in System Settings"), Pulse.green)
        case .denied: (String(localized: "Turned off in System Settings"), Pulse.red)
        default: (String(localized: "Not asked yet"), Pulse.text3)
        }
    }

    private func refresh() async {
        await app.notifications.refreshAuthorization()
        status = app.notifications.authorization
    }

    private func binding(_ key: WritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding {
            app.settings[keyPath: key]
        } set: { on in
            app.settings[keyPath: key] = on
            guard on else { return }
            Task {
                let granted = await app.notifications.requestAuthorizationIfNeeded()
                status = app.notifications.authorization
                if !granted { app.settings[keyPath: key] = false }
            }
        }
    }
}
