import AppKit
import Foundation
import TorrentiaDomain
@preconcurrency import UserNotifications

/// Local notifications. Authorization is requested only when the user turns a notification
/// option on — never at launch — and a denial is handled without nagging.
@MainActor
final class NotificationController: NSObject, UNUserNotificationCenterDelegate {
    unowned let app: AppModel
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private var center: UNUserNotificationCenter? { app.environment.isUITesting ? nil : UNUserNotificationCenter.current() }

    init(app: AppModel) {
        self.app = app
        super.init()
    }

    func activate() {
        center?.delegate = self
        Task { await refreshAuthorization() }
    }

    func refreshAuthorization() async {
        guard let center else { return }
        authorization = await center.notificationSettings().authorizationStatus
    }

    /// Returns whether notifications can be shown after asking (once) if needed.
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        guard let center else { return false }
        await refreshAuthorization()
        switch authorization {
        case .authorized, .provisional: return true
        case .denied: return false
        default:
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            await refreshAuthorization()
            return granted
        }
    }

    /// Posts a notification. `silent` leaves its sound off, for events that play a sound the
    /// user chose in Settings instead.
    func post(title: String, body: String, torrent: TorrentID?, silent: Bool = false) {
        guard let center, authorization == .authorized || authorization == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = silent ? nil : .default
        if let torrent { content.userInfo = ["torrentID": torrent.rawValue] }
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// The alert sounds that ship with macOS, offered for download and seeding events.
    static let systemSounds = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse",
                               "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

    /// Plays a system alert sound by name. Unknown names and UI tests play nothing.
    func play(sound name: String?) {
        guard let name, !app.environment.isUITesting, Self.systemSounds.contains(name) else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let raw = response.notification.request.content.userInfo["torrentID"] as? String
        await MainActor.run {
            NSApp.activate()
            if let raw, let id = TorrentID(raw) {
                app.store.sidebar = .status(.all)
                app.store.selection = [id]
            }
        }
    }
}
