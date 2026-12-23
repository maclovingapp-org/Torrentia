import Foundation
import SwiftUI

/// Process-wide facts decided at launch: where state lives and which QA/testing switches
/// are active. Nothing here changes after launch.
struct AppEnvironment: Sendable {
    let stateDirectory: URL
    let fallbackDownloadsDirectory: URL
    let logsDirectory: URL
    let isUITesting: Bool
    let skipOnboarding: Bool
    let fixtureLibraryCount: Int
    let qaOverrides: QAOverrides
    let allowLocalFixtures: Bool
    let isSandboxed: Bool

    /// In-app stand-ins for system accessibility display settings, used only for visual QA
    /// screenshots. Torrentia never changes system settings; normally these follow the system.
    struct QAOverrides: Sendable, Equatable {
        var reduceTransparency = false
        var increaseContrast = false
        var reduceMotion = false
    }

    static let shared = AppEnvironment.fromProcess()

    static func fromProcess(_ info: ProcessInfo = .processInfo) -> AppEnvironment {
        let args = info.arguments
        func value(after flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        let uiTesting = args.contains("--uitest")
        let stateName = value(after: "--state-name") ?? (uiTesting ? "UITest" : nil)

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let base = support.appendingPathComponent(stateName.map { "Torrentia-\($0)" } ?? "Torrentia", isDirectory: true)
        if args.contains("--reset-state") { try? FileManager.default.removeItem(at: base) }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        var qa = QAOverrides()
        qa.reduceTransparency = args.contains("--qa-reduce-transparency")
        qa.increaseContrast = args.contains("--qa-increase-contrast")
        qa.reduceMotion = args.contains("--qa-reduce-motion")

        return AppEnvironment(
            stateDirectory: base,
            fallbackDownloadsDirectory: base.appendingPathComponent("Downloads", isDirectory: true),
            logsDirectory: base.appendingPathComponent("Logs", isDirectory: true),
            isUITesting: uiTesting,
            skipOnboarding: args.contains("--skip-onboarding"),
            fixtureLibraryCount: value(after: "--fixture-library").flatMap(Int.init) ?? 0,
            qaOverrides: qa,
            allowLocalFixtures: args.contains("--allow-local-fixtures"),
            isSandboxed: info.environment["APP_SANDBOX_CONTAINER_ID"] != nil)
    }

    var resumeDirectory: URL { stateDirectory.appendingPathComponent("Torrents", isDirectory: true) }
    var libraryDatabaseURL: URL { stateDirectory.appendingPathComponent("library.db") }
    var incomingDirectory: URL { stateDirectory.appendingPathComponent("Incoming", isDirectory: true) }

    /// The app-specific scripts folder (~/Library/Application Scripts/<bundle id>) used by
    /// NSUserUnixTask. Torrentia can read it but not write it; the user adds scripts there.
    var applicationScriptsDirectory: URL? {
        try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
    }
}

extension EnvironmentValues {
    @Entry var qaOverrides = AppEnvironment.QAOverrides()
}

/// Accessibility-driven visual decisions for Torrentia's few custom surfaces. System chrome
/// (toolbar, sidebar, inspector) adapts on its own.
struct VisualPolicy {
    var reduceTransparency: Bool
    var increaseContrast: Bool
    var reduceMotion: Bool

    init(environment: EnvironmentValues) {
        let qa = environment.qaOverrides
        reduceTransparency = environment.accessibilityReduceTransparency || qa.reduceTransparency
        increaseContrast = environment.colorSchemeContrast == .increased || qa.increaseContrast
        reduceMotion = environment.accessibilityReduceMotion || qa.reduceMotion
    }

    func animation(_ animation: Animation = .smooth(duration: 0.25)) -> Animation? {
        reduceMotion ? nil : animation
    }
}
