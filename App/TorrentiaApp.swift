import MaclovingOnboarding
import MaclovingAbout
import SwiftUI
import TorrentiaDomain

@main
struct TorrentiaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage("showMenuBarExtra") private var menuBarInserted = false

    var body: some Scene {
        let model = AppDelegate.model
        // One main window: its modals live in AppModel, so a second copy would mirror them.
        Window(String(localized: "Torrentia"), id: WindowID.main) {
            MainWindow()
                .pulseWindow()
                .environment(model)
                .modifier(AppearanceOverrides(environment: model.environment))
        }
        .defaultSize(MainWindow.size)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)   // no title bar, so the window moves by its background
        .windowResizability(.contentSize)         // one fixed size (MainWindow.size)
        .defaultLaunchBehavior(.presented)
        .handlesExternalEvents(matching: [])
        .commands {
            MaclovingAboutCommand()
            MaclovingOnboardingCommand(style: TorrentiaOnboarding.style) { TorrentiaOnboarding.pages(app: model) }
            TorrentiaCommands(model: model)
        }

        Settings {
            SettingsView()
                .pulseWindow()
                .environment(model)
                .modifier(AppearanceOverrides(environment: model.environment))
        }
        .windowBackgroundDragBehavior(.enabled)

        Window(String(localized: "Activity"), id: WindowID.activity) {
            ActivityWindow()
                .pulseWindow()
                .environment(model)
                .modifier(AppearanceOverrides(environment: model.environment))
        }
        .defaultSize(width: 640, height: 460)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)   // no title bar, so the window moves by its background

        Window(String(localized: "RSS Feeds"), id: WindowID.rss) {
            RSSManagerView()
                .pulseWindow()
                .environment(model)
                .modifier(AppearanceOverrides(environment: model.environment))
        }
        .defaultSize(width: 1180, height: 700)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)   // no title bar, so the window moves by its background

        Window(String(localized: "Create Torrent"), id: WindowID.creator) {
            CreateTorrentView()
                .pulseWindow()
                .environment(model)
                .modifier(AppearanceOverrides(environment: model.environment))
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)   // no title bar, so the window moves by its background

        Window(String(localized: "Network Health"), id: WindowID.networkHealth) {
            NetworkHealthView()
                .pulseWindow()
                .environment(model)
                .modifier(AppearanceOverrides(environment: model.environment))
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)   // no title bar, so the window moves by its background

        Window(String(localized: "Log"), id: WindowID.log) {
            LogWindow()
                .pulseWindow()
                .environment(model)
                .modifier(AppearanceOverrides(environment: model.environment))
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)

        Window(String(localized: "Torrentia Help"), id: WindowID.help) {
            HelpView()
                .pulseWindow()
                .modifier(AppearanceOverrides(environment: model.environment))
        }
        .defaultSize(width: 720, height: 560)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)   // no title bar, so the window moves by its background

        MenuBarExtra(isInserted: $menuBarInserted) {
            MenuBarContent()
                .pulseWindow()
                .environment(model)
                .modifier(AppearanceOverrides(environment: model.environment))
        } label: {
            Image("MenuBarIcon")
                .accessibilityLabel(Text("Torrentia"))
        }
        .menuBarExtraStyle(.window)
    }
}

enum WindowID {
    static let main = "main"
    static let activity = "activity"
    static let rss = "rss"
    static let creator = "creator"
    static let networkHealth = "network-health"
    static let help = "help"
    static let log = "log"
}

/// Keeps every scene dark (Torrentia has no light mode) and applies QA accessibility stand-ins.
struct AppearanceOverrides: ViewModifier {
    let environment: AppEnvironment
    func body(content: Content) -> some View {
        content
            .environment(\.qaOverrides, environment.qaOverrides)
            .preferredColorScheme(.dark)
    }
}
