import SwiftUI
import TorrentiaDomain

/// Session graphs and totals in a compact window.
struct ActivityWindow: View {
    @Environment(AppModel.self) private var app
    @State private var range: TimeInterval = 300

    var body: some View {
        let samples = app.history.recent(range)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text(String(localized: "Session Activity"))
                    .font(Pulse.title)
                    .foregroundStyle(Pulse.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                PulseSegmented(selection: $range, options: [
                    (TimeInterval(60), String(localized: "1 min")),
                    (TimeInterval(300), String(localized: "5 min")),
                    (TimeInterval(1800), String(localized: "30 min")),
                    (TimeInterval(3600), String(localized: "1 hour")),
                ], compact: true)
                .accessibilityLabel(Text("Range"))
                .accessibilityIdentifier("activity.range")
            }

            VStack(alignment: .leading, spacing: 0) {
                graphHeader(String(localized: "Download"), Pulse.green)
                RateSparkline(samples: samples.map { Double($0.download) })
                    .frame(minHeight: 120)
                    .padding(.top, 8)
                Rectangle().fill(Pulse.line).frame(height: 1).padding(.horizontal, -16).padding(.vertical, 12)
                graphHeader(String(localized: "Upload"), Pulse.upload)
                RateSparkline(samples: samples.map { Double($0.upload) }, tint: Pulse.upload)
                    .frame(minHeight: 64)
                    .padding(.top, 8)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .pulseCard()

            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    stat(String(localized: "Download"), TransferFormat.speed(app.session.payloadDownloadRate, zeroAsDash: false), "arrow.down", Pulse.green)
                    stat(String(localized: "Upload"), TransferFormat.speed(app.session.payloadUploadRate, zeroAsDash: false), "arrow.up", Pulse.upload)
                    stat(String(localized: "Peers"), "\(app.session.connectedPeers)", "person.2", nil)
                }
                GridRow {
                    stat(String(localized: "Downloaded this session"), TransferFormat.bytes(app.session.sessionDownloaded), "tray.and.arrow.down", nil)
                    stat(String(localized: "Uploaded this session"), TransferFormat.bytes(app.session.sessionUploaded), "tray.and.arrow.up", nil)
                    stat(String(localized: "DHT nodes"), "\(app.session.dhtNodes)", "point.3.connected.trianglepath.dotted", nil)
                }
            }
            AllTimeStatisticsCard()
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 680)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("activityWindow")
    }

    private func graphHeader(_ title: String, _ tint: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(title).pulseLabelStyle()
            Spacer()
            Text(String(localized: "Last \(rangeTitle)")).font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3)
        }
        .accessibilityElement(children: .combine)
    }

    private var rangeTitle: String {
        switch range {
        case 60: String(localized: "minute")
        case 1800: String(localized: "30 minutes")
        case 3600: String(localized: "hour")
        default: String(localized: "5 minutes")
        }
    }

    private func stat(_ title: String, _ value: String, _ symbol: String, _ tint: Color?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 10, weight: .medium)).foregroundStyle(tint ?? Pulse.text3)
                    .accessibilityHidden(true)
                Text(title).pulseLabelStyle().lineLimit(2)
            }
            Text(value)
                .font(Pulse.mono(16, .medium))
                .foregroundStyle(Pulse.text)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pulseCard(radius: 12)
        .accessibilityElement(children: .combine)
    }
}

/// The menu bar extra's panel: a small speed dome, the active torrents, alternative speeds and the
/// two actions people reach for from the menu bar.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let session = app.session
        let limit = app.settings.engine.alternativeSpeedsEnabled ? app.settings.engine.alternativeDownloadLimit : app.settings.engine.downloadLimit
        let peak = max(1, app.history.samples.map(\.download).max() ?? 1)
        let fraction = limit > 0 ? Double(session.payloadDownloadRate) / Double(limit) : Double(session.payloadDownloadRate) / Double(max(peak, session.payloadDownloadRate))
        let active = app.store.rows.values.filter { $0.snapshot.activity.isDownloadingLike && !$0.snapshot.isPaused }
            .sorted { $0.snapshot.downloadRate > $1.snapshot.downloadRate }.prefix(3)
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 4) {
                SpeedDome(fraction: min(1, fraction), idle: session.payloadDownloadRate == 0)
                    .frame(width: 200, height: 96)
                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    LCDText(text: rateNumber(session.payloadDownloadRate), size: 30)
                    Text(rateUnit(session.payloadDownloadRate)).font(Pulse.caption).foregroundStyle(Pulse.text2)
                    Text("· ↑ " + TransferFormat.speed(session.payloadUploadRate, zeroAsDash: false)).font(Pulse.mono(11)).foregroundStyle(Pulse.upload)
                }
                Text(String(localized: "\(app.store.statusCounts[.active] ?? 0) active of \(app.store.rows.count)"))
                    .font(Pulse.caption).foregroundStyle(Pulse.text3)
            }
            .frame(maxWidth: .infinity)
            if !active.isEmpty {
                VStack(spacing: 10) {
                    ForEach(Array(active)) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(row.name).font(Pulse.small).foregroundStyle(Pulse.text).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text("\(Int(row.progress * 100))%").font(Pulse.mono(11)).foregroundStyle(Pulse.text2)
                            }
                            PulseDotProgress(value: row.progress, tint: Pulse.downloading, count: 38)
                        }
                    }
                }
            }
            Rectangle().fill(Pulse.line).frame(height: 1)
            Toggle(String(localized: "Alternative speeds"), isOn: Binding(get: { app.settings.engine.alternativeSpeedsEnabled },
                                                                         set: { app.settings.engine.alternativeSpeedsEnabled = $0 }))
            HStack(spacing: 8) {
                Button(String(localized: "Pause All")) { app.pauseAll() }.frame(maxWidth: .infinity)
                Button(String(localized: "Start All")) { app.startAll() }.frame(maxWidth: .infinity)
            }
            HStack(spacing: 8) {
                Button(String(localized: "Quit")) { NSApp.terminate(nil) }
                    .buttonStyle(.pulseGhost)
                    .keyboardShortcut("q")
                Spacer()
                Button(String(localized: "Show Torrentia")) {
                    NSApp.activate()
                    if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(WindowID.main) == true }) {
                        window.makeKeyAndOrderFront(nil)
                    } else {
                        openWindow(id: WindowID.main)
                    }
                }
                .buttonStyle(.pulsePrimary)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}
