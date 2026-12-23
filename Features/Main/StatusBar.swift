import SwiftUI
import TorrentiaDomain

// MARK: - Home panel

/// The left panel of the home screen: speed against the limit, this session's totals, and the
/// swarm globe.
struct HomePanel: View {
    @Environment(AppModel.self) private var app
    @State private var showLimits = false
    @State private var swarm = SwarmPeers()

    var body: some View {
        let session = app.session
        let rate = session.payloadDownloadRate
        let limit = activeDownloadLimit
        let peak = max(1, app.history.samples.map(\.download).max() ?? 1)
        let fraction = limit > 0 ? Double(rate) / Double(limit) : Double(rate) / Double(max(peak, rate))
        let idle = rate == 0 && session.payloadUploadRate == 0
        // Three sections on one rhythm: speed, this session, swarm. Hairlines separate them and
        // the globe takes whatever height is left.
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(String(localized: "Right now")).pulseLabelStyle()
                Spacer()
                Button { showLimits.toggle() } label: {
                    PulseChip(text: limitTitle, tint: altActive ? Pulse.green : nil)
                }
                .buttonStyle(.plain)
                .pulsePopover(isPresented: $showLimits) { SpeedLimitPopover() }
                .pulseHelp(String(localized: "Change speed limits"))
                .accessibilityIdentifier("status.speeds")
            }

            Button { showLimits.toggle() } label: {
                VStack(spacing: 0) {
                    ZStack(alignment: .bottom) {
                        SpeedDome(fraction: min(1, max(0, fraction)), idle: idle)
                            .frame(width: 236, height: 120)
                        Image(systemName: "arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Pulse.green)
                            .frame(width: 34, height: 34)
                            .background(Pulse.card, in: Circle())
                            .overlay(Circle().strokeBorder(Pulse.line2, lineWidth: 1))
                            .padding(.bottom, 2)
                    }
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        LCDText(text: speedNumber(rate), size: 40)
                        Text(speedUnit(rate)).font(Pulse.small).foregroundStyle(Pulse.text2)
                    }
                    .padding(.top, 12)
                    Text(idle ? String(localized: "Idle") : (limit > 0
                         ? String(localized: "Downloading · \(Int((min(1, fraction)) * 100))% of your limit")
                         : String(localized: "Downloading · no limit set")))
                        .font(Pulse.caption)
                        .foregroundStyle(Pulse.text2)
                        .padding(.top, 4)
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(PulseRowButtonStyle(radius: 12))
            .padding(.top, 8)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("Download speed \(TransferFormat.speed(rate, zeroAsDash: false))"))
            .accessibilityHint(Text("Opens speed limits"))

            hairline

            HStack(alignment: .top, spacing: 16) {
                stat(String(localized: "↓ This session"), TransferFormat.bytes(session.sessionDownloaded),
                     String(localized: "↑ \(TransferFormat.speed(session.payloadUploadRate, zeroAsDash: false)) now"))
                Rectangle().fill(Pulse.line).frame(width: 1).frame(maxHeight: .infinity)
                stat(String(localized: "↑ Shared"), TransferFormat.bytes(session.sessionUploaded), sessionRatio)
            }
            .fixedSize(horizontal: false, vertical: true)

            hairline

            HStack(alignment: .firstTextBaseline) {
                Text(String(localized: "Swarm · all torrents")).pulseLabelStyle()
                Spacer()
                Text(TransferFormat.peers(session.connectedPeers)).font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3)
            }
            // The globe takes all the room that's left, a little wider than the text column so
            // the sphere is as large as the panel allows; the credit sits at the bottom.
            DottedGlobe(peers: PeerLocator.shared.place(swarm.peers))
                .frame(maxWidth: .infinity, minHeight: 150, maxHeight: .infinity)
                .padding(.horizontal, -12)
                .padding(.top, 6)
            if !swarm.peers.isEmpty { PeerLocationCredit().frame(maxWidth: .infinity) }
        }
        .padding(18)
        .pulseCard()
        .task { swarm.start(app: app) }
        .onDisappear { swarm.stop() }
    }

    private var hairline: some View {
        Rectangle().fill(Pulse.line).frame(height: 1).padding(.vertical, 16).accessibilityHidden(true)
    }

    private var altActive: Bool { app.automation?.isAlternativeSpeedActive ?? app.settings.engine.alternativeSpeedsEnabled }

    /// What the engine is really running with: a schedule rule may limit speeds on its own.
    private var effective: EngineConfiguration {
        app.automation?.effectiveEngineConfiguration(app.settings.engine) ?? app.settings.engine
    }

    private var activeDownloadLimit: Int {
        altActive ? effective.alternativeDownloadLimit : effective.downloadLimit
    }

    private var limitTitle: String {
        if altActive { return String(localized: "Alt speed on") }
        let limit = effective.downloadLimit
        return limit > 0 ? String(localized: "Limit \(TransferFormat.limit(limit))") : String(localized: "No limit")
    }

    private var sessionRatio: String {
        let down = app.session.sessionDownloaded
        guard down > 0 else { return String(localized: "nothing yet") }
        return String(localized: "ratio \(TransferFormat.ratio(Double(app.session.sessionUploaded) / Double(down)))")
    }

    private func stat(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Pulse.caption).foregroundStyle(Pulse.text2)
            Text(value).font(Pulse.mono(17, .medium)).foregroundStyle(Pulse.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(Pulse.font(10.5)).foregroundStyle(Pulse.text3).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// "12.4" and "MB/s" from a byte rate.
    private func speedNumber(_ rate: Int64) -> String {
        let text = TransferFormat.speed(rate, zeroAsDash: false)
        return String(text.prefix { $0.isNumber || $0 == "." || $0 == "," })
    }

    private func speedUnit(_ rate: Int64) -> String {
        let text = TransferFormat.speed(rate, zeroAsDash: false)
        return String(text.drop { $0.isNumber || $0 == "." || $0 == "," }).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Status line

/// The line along the bottom of the window: port reachability, DHT, free space, remote access.
struct StatusBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var freeSpace: Int64?

    var body: some View {
        let port = app.listenStatus.listenPort
        let listening = app.session.isListening || !app.listenStatus.listeningEndpoints.isEmpty
        let incoming = app.session.hasIncomingConnections
        HStack(spacing: 18) {
            Button { openWindow(id: WindowID.networkHealth) } label: {
                HStack(spacing: 6) {
                    Circle().fill(!listening ? Pulse.red : (incoming ? Pulse.green : Pulse.amber)).frame(width: 6, height: 6)
                    Text(!listening ? String(localized: "Not listening")
                         : (incoming ? String(localized: "Port \(String(port)) reachable") : String(localized: "Port \(String(port)) · reachability unconfirmed")))
                }
                .foregroundStyle(!listening ? Pulse.red : (incoming ? Pulse.green : Pulse.text2))
            }
            .buttonStyle(PulseRowButtonStyle(radius: 6))
            .pulseHelp(String(localized: "Network Health"))
            .accessibilityIdentifier("status.network")
            .accessibilityValue(Text(incoming ? "Incoming connections observed on port \(port)" : (listening ? "Listening on port \(port); incoming reachability unconfirmed" : "Not listening")))

            if app.settings.engine.enableDHT {
                Text("DHT \(app.session.dhtNodes) " + String(localized: "nodes"))
            }
            if let freeSpace {
                Text(String(localized: "\(TransferFormat.bytes(freeSpace)) free"))
            }
            Text(summary).accessibilityIdentifier("status.summary")
            Spacer(minLength: 8)
            if app.remote.isRunning {
                Label(String(localized: "Remote Access On"), systemImage: "dot.radiowaves.left.and.right")
                    .foregroundStyle(Pulse.green)
                    .pulseHelp(app.remote.status.urls.joined(separator: "\n"))
                    .accessibilityIdentifier("status.remote")
            } else {
                Text(String(localized: "Remote access off"))
            }
        }
        .font(Pulse.mono(10.5))
        .foregroundStyle(Pulse.text3)
        .lineLimit(1)
        .padding(.horizontal, 18)
        .frame(height: 30)
        .task(id: app.downloadFolderPath) {
            while !Task.isCancelled {
                if let path = app.downloadFolderPath,
                   let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
                   let free = values.volumeAvailableCapacityForImportantUsage {
                    freeSpace = free
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var summary: String {
        let store = app.store
        let total = store.rows.count
        let active = store.statusCounts[.active] ?? 0
        return String(localized: "\(TransferFormat.torrents(total)) · \(active) active")
    }
}

/// Speed limits: standard and alternative, with alternative speeds on or off.
struct SpeedLimitPopover: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(localized: "Speed Limits")).font(Pulse.headline)
                Spacer()
                Text("⇧⌘T").font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3)
            }
            Toggle(String(localized: "Use alternative speeds"), isOn: $app.settings.engine.alternativeSpeedsEnabled)
            Rectangle().fill(Pulse.line).frame(height: 1)
            Text(String(localized: "Standard")).pulseLabelStyle()
            SpeedLimitField(title: String(localized: "Download"), bytesPerSecond: $app.settings.engine.downloadLimit)
            SpeedLimitField(title: String(localized: "Upload"), bytesPerSecond: $app.settings.engine.uploadLimit)
            Text(String(localized: "Alternative")).pulseLabelStyle()
            SpeedLimitField(title: String(localized: "Download"), bytesPerSecond: $app.settings.engine.alternativeDownloadLimit)
            SpeedLimitField(title: String(localized: "Upload"), bytesPerSecond: $app.settings.engine.alternativeUploadLimit)
            if let reason = app.automation?.sessionPauseReason {
                Label(reason, systemImage: "pause.circle").font(Pulse.small).foregroundStyle(Pulse.text2)
            }
        }
        .frame(width: 320)
    }
}

// MARK: - Banners

/// Non-modal messages at the top of the list.
struct BannerStack: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if !app.banners.isEmpty {
            VStack(spacing: 8) {
                ForEach(app.banners) { banner in
                    BannerView(banner: banner)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
        }
    }
}

struct BannerView: View {
    @Environment(AppModel.self) private var app
    let banner: Banner

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.16), in: Circle())
                .overlay(Circle().strokeBorder(tint.opacity(0.3), lineWidth: 1))
                .shadow(color: tint.opacity(0.35), radius: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(banner.title).font(Pulse.font(13, .medium)).foregroundStyle(Pulse.text)
                Text(banner.message).font(Pulse.small).foregroundStyle(Pulse.text2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            ForEach(banner.actions, id: \.id) { action in
                Button(action.title) { app.performBannerAction(action, banner: banner) }
                    .buttonStyle(PulseButtonStyle(kind: action.id == banner.actions.last?.id ? .primary : .secondary, compact: true))
            }
            Button { app.dismissBanner(banner.id) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(PulseIconButtonStyle(size: 26))
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background {
            ZStack {
                Pulse.card
                RadialGradient(colors: [tint.opacity(0.2), .clear], center: .topLeading, startRadius: 0, endRadius: 260)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(tint.opacity(0.3), lineWidth: 1))
        .shadow(color: tint.opacity(0.2), radius: 12, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("banner.\(banner.id)")
    }

    private var symbol: String {
        switch banner.kind {
        case .info: "info"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark"
        case .success: "checkmark"
        }
    }

    private var tint: Color {
        switch banner.kind {
        case .info: Pulse.seeding
        case .warning: Pulse.amber
        case .error: Pulse.red
        case .success: Pulse.green
        }
    }
}

// MARK: - Empty states

/// A centred empty state: an optional symbol, a title, one line and actions.
struct PulseEmptyState<Actions: View>: View {
    let title: String
    let message: String
    var symbol: String? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(Pulse.text2)
                    .frame(width: 64, height: 64)
                    .background(Pulse.field, in: Circle())
                    .overlay(Circle().strokeBorder(Pulse.line2, lineWidth: 1))
            }
            Text(title).font(Pulse.font(19)).foregroundStyle(Pulse.text).accessibilityAddTraits(.isHeader)
            Text(message).font(Pulse.small).foregroundStyle(Pulse.text2).multilineTextAlignment(.center).frame(maxWidth: 340)
            actions.padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct EmptyLibraryView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        PulseEmptyState(title: String(localized: "No torrents yet"),
                        message: String(localized: "Open a .torrent file, paste a magnet link, or drag either onto this window.")) {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Button { OpenPanels.chooseTorrents(app) } label: {
                        HStack(spacing: 8) { Text(String(localized: "Open Torrent…")); Text("⌘O").font(Pulse.mono(10.5)).opacity(0.55) }
                    }
                    .buttonStyle(.pulsePrimary)
                    .accessibilityIdentifier("empty.open")
                    Button { app.presentedSheet = .addMagnet } label: {
                        HStack(spacing: 8) { Text(String(localized: "Add Magnet Link…")); Text("⌘L").font(Pulse.mono(10.5)).opacity(0.55) }
                    }
                    .accessibilityIdentifier("empty.magnet")
                }
                if app.isUsingFallbackFolder {
                    Button(String(localized: "Choose Download Folder…")) { app.presentedSheet = .chooseFolder }
                        .buttonStyle(.pulseGhost)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("emptyLibrary")
    }
}

struct NoMatchesView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        PulseEmptyState(title: app.store.searchText.isEmpty ? String(localized: "Nothing here") : String(localized: "No matches"),
                        message: app.store.searchText.isEmpty
                            ? String(localized: "No torrents match this filter right now.")
                            : String(localized: "No torrent names, files, trackers or labels match “\(app.store.searchText)”."),
                        symbol: app.store.searchText.isEmpty ? "tray" : "magnifyingglass") {
            Button(String(localized: "Show All Torrents")) {
                app.store.searchText = ""
                app.store.sidebar = .status(.all)
            }
        }
    }
}

struct EngineFailedView: View {
    let message: String
    var body: some View {
        PulseEmptyState(title: String(localized: "The transfer engine couldn’t start"),
                        message: message + "\n" + String(localized: "Your torrents and downloaded data are untouched. Try quitting and reopening Torrentia; if it persists, export diagnostics from the File menu."),
                        symbol: "exclamationmark.triangle") { EmptyView() }
    }
}
