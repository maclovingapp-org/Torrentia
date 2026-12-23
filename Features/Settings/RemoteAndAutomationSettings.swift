import AppKit
import SwiftUI
import TorrentiaDomain
import TorrentiaPersistence
import TorrentiaRemote

// MARK: - Remote Access

struct RemoteSettings: View {
    @Environment(AppModel.self) private var app
    @State private var confirmLAN = false
    @State private var customPassword = ""
    @State private var passwordError: String?
    @State private var audit: [AuditEntry] = []
    @State private var networksText = ""

    var body: some View {
        @Bindable var app = app
        let remote = app.remote!
        SettingsPage {
            SettingsGroup(footer: String(localized: "Off by default. When on, it listens only on this Mac (loopback) unless you also allow the local network below. It is never exposed to the internet by router port mapping.")) {
                SettingsSwitch(String(localized: "Enable Remote Access"),
                               hint: String(localized: "A web interface for starting, pausing, adding and removing torrents from a browser."),
                               isOn: $app.settings.remote.isEnabled)
                    .accessibilityIdentifier("settings.remote.enabled")
                if remote.isRunning {
                    ForEach(remote.status.urls, id: \.self) { url in
                        SettingsRow(title: String(localized: "Address")) {
                            HStack(spacing: 8) {
                                Text(url).font(Pulse.mono(12)).foregroundStyle(Pulse.text).textSelection(.enabled).lineLimit(1)
                                Button(String(localized: "Open")) { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
                                    .buttonStyle(.settingsCompact)
                            }
                        }
                    }
                } else if let error = remote.lastError {
                    SettingsWarning(text: error)
                }
            }

            SettingsGroup(title: String(localized: "Access")) {
                SettingsSwitch(String(localized: "Allow devices on the local network"),
                               hint: String(localized: "Requires HTTPS with a certificate generated on this Mac. macOS may ask for Local Network access."),
                               isOn: Binding(get: { app.settings.remote.allowLAN }, set: { newValue in
                                   if newValue { confirmLAN = true } else { app.settings.remote.allowLAN = false }
                               }))
                    .accessibilityIdentifier("settings.remote.lan")
                if app.settings.remote.allowLAN {
                    if let fingerprint = app.settings.remoteCertificateFingerprint {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(String(localized: "Certificate fingerprint (SHA-256)")).font(Pulse.body).foregroundStyle(Pulse.text)
                            Text(fingerprint).font(Pulse.mono(11)).foregroundStyle(Pulse.text2).textSelection(.enabled).lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                            SettingsNote(text: String(localized: "Your browser will warn that the certificate is self-signed. Compare this fingerprint before trusting it."))
                        }
                    }
                    SettingsRow(title: String(localized: "Certificate")) {
                        Button(String(localized: "Generate New Certificate")) {
                            try? remote.regenerateCertificate()
                            Task { await remote.configurationChanged() }
                        }
                        .buttonStyle(.settingsCompact)
                    }
                    SettingsRow(title: String(localized: "Allowed networks"),
                                hint: String(localized: "CIDR ranges, comma-separated. Press Return to apply. Leave empty to allow private and link-local addresses only.")) {
                        SettingsField(prompt: "192.168.1.0/24", text: $networksText, monospaced: true) {
                            app.settings.remote.allowedNetworks = networksText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        }
                        .frame(width: 220)
                    }
                }
                if app.settings.remote.allowLAN {
                    SettingsSwitch(String(localized: "Announce on the network with Bonjour"),
                                   hint: String(localized: "Shows as “Torrentia on this Mac” to devices that browse for it."),
                                   isOn: $app.settings.remote.advertiseOnNetwork)
                }
                SettingsStepperRow(title: String(localized: "Port"), value: $app.settings.remote.port, range: 1024...65535,
                                   format: { String($0) })
                SettingsStepperRow(title: String(localized: "Sign-ins expire after"), value: $app.settings.remote.sessionLifetimeMinutes,
                                   range: 5...10_080, step: 30, format: { TransferFormat.duration(TimeInterval($0 * 60)) })
                ForEach(app.settings.remote.validationProblems(), id: \.self) { SettingsWarning(text: $0) }
            }

            SettingsGroup(title: String(localized: "Transmission apps"),
                          footer: String(localized: "Lets apps made for Transmission (Transmission Remote GUI, Transdroid, Transmissionic and others) control Torrentia. Sign in with this user name and the Remote Access password.")) {
                SettingsSwitch(String(localized: "Accept the Transmission remote protocol"), isOn: $app.settings.remote.transmissionRPCEnabled)
                    .accessibilityIdentifier("settings.remote.transmission")
                if app.settings.remote.transmissionRPCEnabled {
                    SettingsRow(title: String(localized: "User name")) {
                        SettingsField(prompt: "torrentia", text: $app.settings.remote.transmissionUsername, monospaced: true)
                            .frame(width: 180)
                    }
                    SettingsRow(title: String(localized: "In the app, use"),
                                hint: String(localized: "Turn on SSL or HTTPS in the app and accept the certificate, then check the fingerprint above.")) {
                        Text("https · " + String(app.settings.remote.port) + " · /transmission/rpc").font(Pulse.mono(12)).foregroundStyle(Pulse.text2)
                            .textSelection(.enabled)
                    }
                    SettingsSwitch(String(localized: "Also allow unencrypted connections"),
                                   hint: String(localized: "For apps that can’t accept the certificate. Anyone on the network could read the password and what you download."),
                                   isOn: $app.settings.remote.plainHTTPForTransmission)
                        .accessibilityIdentifier("settings.remote.transmissionPlain")
                    if app.settings.remote.plainHTTPForTransmission {
                        SettingsStepperRow(title: String(localized: "Unencrypted port"), value: $app.settings.remote.plainHTTPPort, range: 1024...65535,
                                           format: { String($0) })
                        SettingsWarning(text: app.settings.remote.allowLAN
                            ? String(localized: "Unencrypted: devices on your network can see the password. Use it only on a network you trust.")
                            : String(localized: "Only apps on this Mac can connect until you allow devices on the local network."))
                        if remote.plainStatus.isRunning {
                            SettingsRow(title: String(localized: "Unencrypted address")) {
                                Text("http · " + String(remote.plainStatus.boundPort) + " · /transmission/rpc").font(Pulse.mono(12)).foregroundStyle(Pulse.text2)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }

            SettingsGroup(title: String(localized: "Sign-in"),
                          footer: String(localized: "Pairing codes let a browser sign in once without the password. Credentials never appear in URLs.")) {
                if let password = remote.revealedPassword {
                    VStack(alignment: .leading, spacing: 8) {
                        SettingsRow(title: String(localized: "New password")) {
                            HStack(spacing: 8) {
                                Button(String(localized: "Copy")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(password, forType: .string)
                                }
                                .buttonStyle(.settingsCompact)
                                Button(String(localized: "Hide")) { remote.revealedPassword = nil }
                                    .buttonStyle(.settingsCompact)
                            }
                        }
                        Text(password).font(Pulse.mono(14, .medium)).foregroundStyle(Pulse.text).textSelection(.enabled)
                        SettingsNote(text: String(localized: "Shown once. Torrentia stores only a salted hash in the Keychain."))
                    }
                } else {
                    SettingsRow(title: String(localized: "Password")) {
                        SettingsValue(text: remote.hasPassword ? String(localized: "Set (stored as a hash in the Keychain)") : String(localized: "Not set"))
                    }
                }
                SettingsRow(title: remote.hasPassword ? String(localized: "Change password") : String(localized: "Create password")) {
                    Button(String(localized: "Generate Strong Password")) { Task { await remote.regeneratePassword() } }
                        .buttonStyle(.settingsCompact)
                }
                VStack(alignment: .leading, spacing: 6) {
                    SettingsRow(title: String(localized: "Or set your own"), hint: String(localized: "12 or more characters.")) {
                        HStack(spacing: 8) {
                            SettingsField(prompt: String(localized: "Password"), text: $customPassword, secure: true)
                                .frame(width: 200)
                            Button(String(localized: "Set")) {
                                Task {
                                    do { try await remote.setPassword(customPassword); customPassword = ""; passwordError = nil }
                                    catch { passwordError = error.localizedDescription }
                                }
                            }
                            .buttonStyle(.settingsCompact)
                            .disabled(customPassword.count < 12)
                        }
                    }
                    if let passwordError {
                        SettingsWarning(text: passwordError, symbol: "xmark.octagon.fill", tint: Pulse.red)
                    }
                }
                HStack(spacing: 12) {
                    Button(String(localized: "Create Pairing Code")) { Task { await remote.createPairingCode() } }
                        .buttonStyle(.settingsCompact)
                        .disabled(!remote.isRunning)
                    if let code = remote.pairingCode {
                        Text(code.code).font(Pulse.mono(18, .semibold)).foregroundStyle(Pulse.text).textSelection(.enabled)
                            .accessibilityIdentifier("settings.remote.pairingCode")
                        Text("Single use, expires \(Text(code.expires, style: .relative))").font(Pulse.caption).foregroundStyle(Pulse.text3)
                    }
                    Spacer(minLength: 0)
                }
            }

            SettingsGroup(title: String(localized: "Signed-in browsers")) {
                if remote.sessions.isEmpty {
                    Text(String(localized: "None")).font(Pulse.small).foregroundStyle(Pulse.text3)
                }
                ForEach(remote.sessions) { session in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.remoteAddress).font(Pulse.mono(12)).foregroundStyle(Pulse.text)
                            Text(session.userAgent ?? "").font(Pulse.caption).foregroundStyle(Pulse.text3).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text("Expires \(Text(session.expires, style: .relative))").font(Pulse.caption).foregroundStyle(Pulse.text3)
                        Button(String(localized: "Sign Out")) { Task { await remote.revoke(session.id) } }
                            .buttonStyle(.settingsCompact)
                    }
                    .accessibilityElement(children: .contain)
                }
                if !remote.sessions.isEmpty {
                    HStack {
                        Spacer()
                        Button(String(localized: "Sign Out Everywhere")) { Task { await remote.revokeAll() } }
                            .buttonStyle(PulseButtonStyle(kind: .destructive, compact: true))
                    }
                }
            }

            SettingsGroup(title: String(localized: "Access log")) {
                if audit.isEmpty {
                    Text(String(localized: "No remote access yet.")).font(Pulse.small).foregroundStyle(Pulse.text3)
                }
                ForEach(audit.prefix(40)) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(entry.succeeded ? Pulse.green : Pulse.red)
                            .accessibilityLabel(entry.succeeded ? Text("Succeeded") : Text("Failed"))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.event).font(Pulse.mono(12)).foregroundStyle(Pulse.text)
                            Text(entry.detail).font(Pulse.caption).foregroundStyle(Pulse.text3).lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Text(entry.date, style: .time).font(Pulse.mono(11)).foregroundStyle(Pulse.text3)
                    }
                    .accessibilityElement(children: .combine)
                }
                HStack {
                    Button(String(localized: "Refresh")) { Task { audit = await remote.auditEntries(); await remote.refreshSessions() } }
                        .buttonStyle(.settingsCompact)
                    Spacer()
                }
            }
        }
        .task {
            networksText = app.settings.remote.allowedNetworks.joined(separator: ", ")
            audit = await remote.auditEntries()
            await remote.refreshSessions()
        }
        .pulseConfirm(String(localized: "Allow Remote Access from the local network?"), isPresented: $confirmLAN,
                      message: String(localized: "Other devices on this network will be able to reach Torrentia’s sign-in page over HTTPS. Only people with your password or a pairing code can sign in. Torrentia never opens this port on your router."),
                      actions: [
                        PulseConfirmAction(title: String(localized: "Cancel"), role: .cancel),
                        PulseConfirmAction(title: String(localized: "Allow on Local Network"), role: .primary) {
                            app.settings.remote.allowLAN = true
                        },
                      ])
    }
}

// MARK: - RSS & Automation

struct AutomationSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var confirmScripts = false

    var body: some View {
        @Bindable var app = app
        let scriptsDirectory = app.environment.applicationScriptsDirectory
        SettingsPage {
            SettingsGroup(title: "RSS") {
                SettingsSwitch(String(localized: "Refresh RSS feeds and run download rules"), isOn: $app.settings.rssEnabled)
                SettingsRow(title: String(localized: "Feeds and rules")) {
                    Button(String(localized: "Open RSS Feeds…")) { openWindow(id: WindowID.rss) }
                        .buttonStyle(.settingsCompact)
                }
            }
            SettingsGroup(title: String(localized: "When a download completes"),
                          footer: String(localized: "Torrentia never opens or runs downloaded files on its own.")) {
                SettingsSwitch(String(localized: "Reveal in Finder"), isOn: $app.settings.completionActions.revealInFinder)
                SettingsSwitch(String(localized: "Stop seeding"), isOn: $app.settings.completionActions.stopSeeding)
                SettingsRow(title: String(localized: "Apply label")) {
                    PulsePicker(title: String(localized: "Apply label"), selection: $app.settings.completionActions.applyLabel,
                                options: [(value: UUID?.none, title: String(localized: "None"))]
                                    + app.settings.labels.map { (value: UUID?.some($0.id), title: $0.name) })
                }
                SettingsRow(title: String(localized: "Move to"),
                            hint: app.settings.completionActions.moveToBookmark == nil ? String(localized: "Don’t move") : String(localized: "Chosen folder")) {
                    HStack(spacing: 8) {
                        if app.settings.completionActions.moveToBookmark != nil {
                            Button(String(localized: "Clear")) { app.settings.completionActions.moveToBookmark = nil }
                                .buttonStyle(.settingsCompact)
                        }
                        Button(String(localized: "Choose…")) {
                            if let url = OpenPanels.chooseFolder(message: String(localized: "Move completed downloads to…")) {
                                Task {
                                    if let r = try? await app.bookmarks.remember(url, role: .movedData, key: "completion-move") {
                                        app.settings.completionActions.moveToBookmark = r.id
                                    }
                                }
                            }
                        }
                        .buttonStyle(.settingsCompact)
                    }
                }
                SettingsRow(title: String(localized: "Open with"),
                            hint: app.settings.completionActions.openWithAppBookmark == nil ? String(localized: "Nothing") : String(localized: "Chosen app")) {
                    HStack(spacing: 8) {
                        if app.settings.completionActions.openWithAppBookmark != nil {
                            Button(String(localized: "Clear")) { app.settings.completionActions.openWithAppBookmark = nil }
                                .buttonStyle(.settingsCompact)
                        }
                        Button(String(localized: "Choose App…")) {
                            if let url = OpenPanels.chooseApplication() {
                                Task {
                                    if let r = try? await app.bookmarks.remember(url, role: .app, key: "completion-app") {
                                        app.settings.completionActions.openWithAppBookmark = r.id
                                    }
                                }
                            }
                        }
                        .buttonStyle(.settingsCompact)
                    }
                }
            }
            SettingsGroup(title: String(localized: "Scripts"),
                          footer: String(localized: "For safety, macOS only lets Torrentia run scripts you place in ~/Library/Application Scripts/com.macloving.torrentia yourself.")) {
                SettingsSwitch(String(localized: "Run a script from the Application Scripts folder"),
                               hint: String(localized: "Advanced. Off by default."),
                               isOn: Binding(get: { app.settings.completionActions.scriptsEnabled }, set: { on in
                                   if on { confirmScripts = true } else { app.settings.completionActions.scriptsEnabled = false }
                               }))
                    .accessibilityIdentifier("settings.scripts.enabled")
                if app.settings.completionActions.scriptsEnabled, let scriptsDirectory {
                    let scripts = UserScriptRunner.availableScripts(in: scriptsDirectory)
                    SettingsRow(title: String(localized: "Script")) {
                        PulsePicker(title: String(localized: "Script"), selection: $app.settings.completionActions.scriptName,
                                    options: [(value: String?.none, title: String(localized: "None"))]
                                        + scripts.map { (value: String?.some($0), title: $0) })
                    }
                    ForEach(AppSettings.CompletionActionSettings.ScriptEvent.allCases) { event in
                        SettingsSwitch(event.title, isOn: Binding(
                            get: { app.settings.completionActions.scriptEvents.contains(event) },
                            set: { if $0 { app.settings.completionActions.scriptEvents.insert(event) } else { app.settings.completionActions.scriptEvents.remove(event) } }))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button(String(localized: "Show Scripts Folder")) {
                            try? FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([scriptsDirectory])
                        }
                        .buttonStyle(.settingsCompact)
                        if let name = app.settings.completionActions.scriptName {
                            SettingsNote(text: String(localized: "Torrentia will run “\(name)” with arguments: <event> <torrent id>. Details (name, folder, size, labels) arrive as JSON on standard input, never on the command line and never through a shell."))
                        }
                    }
                }
            }
        }
        .pulseConfirm(String(localized: "Run scripts when torrents change?"), isPresented: $confirmScripts,
                      message: String(localized: "Scripts run with your permissions outside Torrentia’s sandbox. Only enable this for scripts you wrote or trust. Torrent names are passed as data, never as commands."),
                      actions: [
                        PulseConfirmAction(title: String(localized: "Cancel"), role: .cancel),
                        PulseConfirmAction(title: String(localized: "Enable Scripts"), role: .primary) {
                            app.settings.completionActions.scriptsEnabled = true
                        },
                      ])
    }
}
