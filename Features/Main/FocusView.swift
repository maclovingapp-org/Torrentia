import SwiftUI
import TorrentiaDomain

/// One torrent, full window: the glowing state card on the left, a tab's details on the right.
/// ← / → move between torrents in the current list; Esc or the back button returns home.
struct FocusView: View {
    let id: TorrentID
    @Environment(AppModel.self) private var app
    @State private var model = InspectorModel()
    @State private var showMore = false
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var app = app
        if let row = app.store.rows[id] {
            let s = model.snapshot(for: row)
            let style = StateStyle(s, stalled: row.isStalled)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button { close() } label: {
                        HStack(spacing: 6) { Image(systemName: "chevron.left"); Text(String(localized: "Library")) }
                    }
                    .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                    .pulseHelp(String(localized: "Back to the library (Esc)"))
                    .accessibilityIdentifier("focus.back")

                    PulseSegmented(selection: $app.inspectorTab, options: InspectorTab.allCases.map { ($0, $0.title) })
                        .accessibilityIdentifier("inspector.tabs")

                    Spacer(minLength: 8)

                    Button(String(localized: "Show in Finder")) { app.revealInFinder([id]) }
                    if s.isPaused {
                        Button { app.start([id]) } label: { Label(String(localized: "Resume"), systemImage: "play.fill").labelStyle(.titleAndIcon) }
                            .buttonStyle(.pulsePrimary)
                    } else {
                        Button { app.pause([id]) } label: { Label(String(localized: "Pause"), systemImage: "pause.fill").labelStyle(.titleAndIcon) }
                            .buttonStyle(.pulsePrimary)
                    }
                    Button { showMore.toggle() } label: { Image(systemName: "ellipsis") }
                        .buttonStyle(PulseIconButtonStyle(size: 32))
                        .accessibilityLabel(Text("More"))
                        .pulseMenu(isPresented: $showMore) { TorrentMenu.items(for: [id], app: app) }
                }
                .padding(.leading, 84)
                .padding(.trailing, 14)
                .frame(height: 56)

                HStack(alignment: .top, spacing: 12) {
                    FocusSideColumn(row: row, snapshot: s, style: style, model: model, onStep: step)
                        .frame(width: 320)
                    Group {
                        switch app.inspectorTab {
                        case .overview: FocusOverviewPane(row: row, snapshot: s, model: model)
                        case .activity: FocusActivityPane(snapshot: s, model: model)
                        case .files: FilesPane(row: row, model: model)
                        case .peers: FocusPeersPane(snapshot: s, model: model)
                        case .trackers: TrackersPane(row: row, model: model)
                        case .pieces: PiecesPane(row: row, model: model)
                        case .options: OptionsPane(row: row)
                        }
                    }
                    // Each torrent gets its own pane, so notes, file selection and scroll position
                    // never carry over to the next one.
                    .id(id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .pulseCard()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .task(id: "\(id.rawValue)|\(app.inspectorTab.rawValue)") {
                model.bind(id, tab: app.inspectorTab, app: app)
            }
            .onDisappear { model.stop() }
            // Keys only arrive while something here has focus, so the screen takes it on opening.
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = true }
            .onKeyPress(.leftArrow) { step(-1); return .handled }
            .onKeyPress(.rightArrow) { step(1); return .handled }
            .onExitCommand { close() }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("inspector")
        } else {
            Color.clear.onAppear { close() }
        }
    }

    private func close() { app.isInspectorPresented = false }

    private func step(_ delta: Int) {
        let rows = app.store.visibleRows
        guard let index = rows.firstIndex(where: { $0.id == id }), !rows.isEmpty else { return }
        let next = (index + delta + rows.count) % rows.count
        app.store.selection = [rows[next].id]
    }
}

// MARK: - Left column

private struct FocusGlobeLegend: View {
    let color: Color
    let text: String
    var body: some View { HStack(spacing: 5) { Circle().fill(color).frame(width: 7, height: 7); Text(text) } }
}

/// The side column's globe. It's a view of its own, so the column's speed and progress updates
/// don't place every peer again.
private struct FocusGlobe: View {
    let id: TorrentID
    @Environment(AppModel.self) private var app
    @State private var swarm = SwarmPeers()

    var body: some View {
        VStack(spacing: 6) {
            DottedGlobe(peers: PeerLocator.shared.place(swarm.peers))
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: 220)
            if !swarm.peers.isEmpty {
                HStack(spacing: 12) {
                    FocusGlobeLegend(color: Pulse.green, text: String(localized: "sending to you"))
                    FocusGlobeLegend(color: Pulse.upload, text: String(localized: "you send"))
                }
                .font(Pulse.font(10.5)).foregroundStyle(Pulse.text2)
            }
        }
        .task(id: id) { swarm.start(app: app, only: id) }
        .onDisappear { swarm.stop() }
    }
}

private struct FocusSideColumn: View {
    let row: TorrentRow
    let snapshot: TorrentSnapshot
    let style: StateStyle
    let model: InspectorModel
    let onStep: (Int) -> Void
    @Environment(AppModel.self) private var app
    @State private var hovered = false

    var body: some View {
        let s = snapshot
        let rows = app.store.visibleRows
        let index = rows.firstIndex { $0.id == row.id }
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(style.title).font(Pulse.font(14))
                    Spacer()
                    Image(systemName: style.symbol).font(.system(size: 12)).opacity(0.85)
                }
                .foregroundStyle(.white)
                Spacer(minLength: 8)
                VStack(spacing: 8) {
                    LCDText(text: heroValue(s), size: 58, color: .white)
                    Text(heroCaption(s)).font(Pulse.font(12.5, .light)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 8)
                PulseDotProgress(value: s.progress, tint: .white, count: 34, dot: 4)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(height: 232)
            .background(StateCardBackground(tint: style.tint))
            .scaleEffect(hovered ? 1.01 : 1)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.18), value: hovered)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("\(style.title), \(TransferFormat.percent(s.progress))"))

            TorrentNameLabel(row: row, name: s.name)

            if let index { HStack(spacing: 10) {
                Button { onStep(-1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(PulseIconButtonStyle(size: 26))
                    .accessibilityLabel(Text("Previous torrent"))
                Text("\(index + 1) " + String(localized: "of") + " \(rows.count)").font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3)
                Button { onStep(1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(PulseIconButtonStyle(size: 26))
                    .accessibilityLabel(Text("Next torrent"))
            } }

            if let error = s.errorMessage {
                VStack(alignment: .leading, spacing: 8) {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(Pulse.small).foregroundStyle(Pulse.red)
                    Button(String(localized: "Clear Error and Retry")) {
                        Task { await app.engine.clearErrors([s.id]); app.start([s.id]) }
                    }
                    .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Pulse.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Pulse.red.opacity(0.3), lineWidth: 1))
            }

            // This torrent's peers on the globe (the Peers tab has the big one).
            if app.inspectorTab != .peers {
                FocusGlobe(id: row.id).layoutPriority(-1)
                Spacer(minLength: 0)
            } else {
                // The Peers tab has the globe, so this space shows the torrent's speed instead.
                // The tile takes all the room down to the control capsule.
                FocusSpeedTile(snapshot: s, history: model.rateHistory)
            }

            // The control capsule: ratio, and the two actions people reach for here.
            VStack(spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TransferFormat.ratio(s.ratio)).font(Pulse.mono(13))
                        Text(String(localized: "Ratio")).pulseLabelStyle()
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(TransferFormat.bytes(s.allTimeUploaded)).font(Pulse.mono(13))
                        Text(String(localized: "Uploaded")).pulseLabelStyle()
                    }
                }
                HStack(spacing: 8) {
                    Button { app.verify([s.id]) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(PulseIconButtonStyle(size: 36))
                        .pulseHelp(String(localized: "Verify local data"))
                        .accessibilityLabel(Text("Verify local data"))
                    Button { app.reannounce([s.id]) } label: {
                        HStack {
                            Text(String(localized: "Ask trackers for more peers")).lineLimit(1)
                            Spacer(minLength: 4)
                            Image(systemName: "antenna.radiowaves.left.and.right")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PulseButtonStyle(kind: .secondary))
                }
            }
            .padding(14)
            .background {
                ZStack {
                    Pulse.card
                    RadialGradient(colors: [Pulse.seeding.opacity(0.28), .clear], center: UnitPoint(x: 0.5, y: -0.25), startRadius: 0, endRadius: 220)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
        }
        .frame(maxHeight: .infinity)
    }

    private func heroValue(_ s: TorrentSnapshot) -> String {
        if s.activity.isComplete { return TransferFormat.ratio(s.ratio) }
        if !s.hasMetadata { return "--" }
        return "\(Int((s.progress * 100).rounded(.down)))%"
    }

    private func heroCaption(_ s: TorrentSnapshot) -> String {
        if s.activity.isComplete { return String(localized: "ratio · \(TransferFormat.bytes(s.wantedBytes))") }
        if !s.hasMetadata { return String(localized: "Waiting for metadata") }
        if s.activity.isDownloadingLike, let eta = s.eta {
            return "\(TransferFormat.bytes(s.wantedDoneBytes)) " + String(localized: "of") + " \(TransferFormat.bytes(s.wantedBytes)) · \(TransferFormat.eta(eta))"
        }
        return "\(TransferFormat.bytes(s.wantedDoneBytes)) " + String(localized: "of") + " \(TransferFormat.bytes(s.wantedBytes))"
    }
}

/// This torrent's speed right now and over the last minutes: download and upload on one scale.
struct FocusSpeedTile: View {
    let snapshot: TorrentSnapshot
    let history: [SpeedSample]

    var body: some View {
        let s = snapshot
        let ceiling = history.map { Double(max($0.download, $0.upload)) }.max() ?? 0
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 6) {
                HStack {
                    Text(String(localized: "Download")).pulseLabelStyle()
                    Spacer(minLength: 8)
                    Text(String(localized: "Upload")).pulseLabelStyle()
                }
                HStack(alignment: .bottom) {
                    rate(s.downloadRate, Pulse.green, size: 30)
                    Spacer(minLength: 8)
                    rate(s.uploadRate, Pulse.upload, size: 20)
                }
            }
            ZStack {
                RateSparkline(samples: history.map { Double($0.download) }, ceiling: ceiling)
                RateSparkline(samples: history.map { Double($0.upload) }, tint: Pulse.upload, ceiling: ceiling, showsGrid: false)
            }
            .frame(minHeight: 0, maxHeight: .infinity)
            Text(history.count < 3 ? String(localized: "History builds up while this view is open") : String(localized: "Recent speed"))
                .font(Pulse.caption).foregroundStyle(Pulse.text3).lineLimit(1)
        }
        .padding(14)
        .background(Pulse.card)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Speed"))
        .accessibilityValue(Text("Download \(TransferFormat.speed(s.downloadRate, zeroAsDash: false)), upload \(TransferFormat.speed(s.uploadRate, zeroAsDash: false))"))
    }

    private func rate(_ value: Int64, _ tint: Color, size: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: 5) {
            LCDText(text: rateNumber(value), size: size, color: tint)
            Text(rateUnit(value)).font(Pulse.caption).foregroundStyle(Pulse.text2)
        }
    }
}

/// Download and upload over the last minutes, on one scale.
private struct FocusRateChart: View {
    let history: [SpeedSample]

    var body: some View {
        let ceiling = Double(history.lazy.map { max($0.download, $0.upload) }.max() ?? 0)
        VStack(spacing: 16) {
            ZStack {
                RateSparkline(samples: history.map { Double($0.download) }, ceiling: ceiling)
                RateSparkline(samples: history.map { Double($0.upload) }, tint: Pulse.upload, ceiling: ceiling, showsGrid: false)
            }
            .frame(height: 86)
            HStack(spacing: 12) {
                Text(history.count < 3 ? String(localized: "History builds up while this view is open") : String(localized: "Recent speed"))
                Spacer(minLength: 8)
                FocusGlobeLegend(color: Pulse.green, text: String(localized: "Down"))
                FocusGlobeLegend(color: Pulse.upload, text: String(localized: "Up"))
            }
            .font(Pulse.caption).foregroundStyle(Pulse.text2)
        }
    }
}

// MARK: - Overview

struct FocusOverviewPane: View {
    let row: TorrentRow
    let snapshot: TorrentSnapshot
    let model: InspectorModel
    @Environment(AppModel.self) private var app
    @State private var notes = ""

    var body: some View {
        let s = snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Labels share one line and the digits another, whatever their sizes.
                VStack(spacing: 6) {
                    HStack {
                        Text(String(localized: "Download")).pulseLabelStyle()
                        Spacer(minLength: 8)
                        Text(String(localized: "Upload")).pulseLabelStyle()
                    }
                    HStack(alignment: .bottom) {
                        HStack(alignment: .bottom, spacing: 6) {
                            LCDText(text: rateNumber(s.downloadRate), size: 44, color: Pulse.green)
                            Text(rateUnit(s.downloadRate)).font(Pulse.small).foregroundStyle(Pulse.text2)
                        }
                        Spacer(minLength: 8)
                        HStack(alignment: .bottom, spacing: 5) {
                            LCDText(text: rateNumber(s.uploadRate), size: 26, color: Pulse.upload)
                            Text(rateUnit(s.uploadRate)).font(Pulse.caption).foregroundStyle(Pulse.text2)
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Speed"))
                .accessibilityValue(Text("Download \(TransferFormat.speed(s.downloadRate, zeroAsDash: false)), upload \(TransferFormat.speed(s.uploadRate, zeroAsDash: false))"))
                FocusRateChart(history: model.rateHistory)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), alignment: .leading, spacing: 0) {
                    stat(String(localized: "Downloaded"), TransferFormat.bytes(s.wantedDoneBytes))
                    stat(String(localized: "Uploaded"), TransferFormat.bytes(s.allTimeUploaded))
                    stat(String(localized: "Ratio"), TransferFormat.ratio(s.ratio))
                    stat(String(localized: "Peers"), "\(s.connectedPeers)" + (s.swarmLeechers.map { " " + String(localized: "of") + " \($0 + (s.swarmSeeds ?? 0))" } ?? ""))
                    stat(String(localized: "Seeds"), "\(s.connectedSeeds)")
                    stat(String(localized: "Availability"), s.distributedCopies.map { TransferFormat.ratio($0) } ?? "–")
                    stat(String(localized: "Time left"), s.activity.isDownloadingLike ? TransferFormat.eta(s.eta) : "–")
                    stat(String(localized: "Added"), TransferFormat.date(s.addedDate))
                    stat(String(localized: "Completed"), TransferFormat.date(s.completedDate))
                }

                VStack(alignment: .leading, spacing: 8) {
                    PaneHeader(title: String(localized: "Location"))
                    HStack(spacing: 10) {
                        Text(s.savePath).font(Pulse.mono(11.5)).foregroundStyle(Pulse.text).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button(String(localized: "Reveal")) { app.revealInFinder([s.id]) }
                            .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                        Button(String(localized: "Move…")) { app.presentedSheet = .moveData([s.id]) }
                            .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous).strokeBorder(Pulse.fieldLine, lineWidth: 1))
                }

                let labels = app.settings.labels.filter { row.labelIDs.contains($0.id) }
                if !labels.isEmpty {
                    HStack(spacing: 6) { ForEach(labels) { LabelChip(label: $0) } }
                }

                VStack(alignment: .leading, spacing: 4) {
                    PaneHeader(title: String(localized: "Torrent"))
                    InfoGrid {
                        if row.originalName != s.name { InfoRow(String(localized: "Original name"), row.originalName, selectable: true) }
                        InfoRow(String(localized: "Protocol"), s.protocolVersion.displayName)
                        if let v1 = s.infoHashes.v1 { InfoRow(String(localized: "Info hash v1"), v1, monospaced: true, selectable: true) }
                        if let v2 = s.infoHashes.v2 { InfoRow(String(localized: "Info hash v2"), v2, monospaced: true, selectable: true) }
                        InfoRow(String(localized: "Privacy"), s.isPrivate ? String(localized: "Private (DHT, PEX and LSD off)") : String(localized: "Public"))
                        if s.numPieces > 0 { InfoRow(String(localized: "Pieces"), "\(TransferFormat.count(s.numPieces)) × \(TransferFormat.pieceSize(s.pieceLength))") }
                        InfoRow(String(localized: "Wasted"), TransferFormat.bytes(s.wastedBytes)
                                + (s.failedBytes > 0 ? " (\(TransferFormat.bytes(s.failedBytes)) " + String(localized: "failed checks") + ")" : ""))
                        InfoRow(String(localized: "Active for"), TransferFormat.duration(s.activeDuration))
                        if let meta = model.metadata {
                            if let creator = meta.creator { InfoRow(String(localized: "Created by"), creator) }
                            if let date = meta.creationDate { InfoRow(String(localized: "Created on"), TransferFormat.date(date)) }
                            if let comment = meta.comment { InfoRow(String(localized: "Comment"), comment, selectable: true) }
                        }
                        if let source = app.userMetadata[s.id]?.sourceDescription { InfoRow(String(localized: "Source"), source) }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    PaneHeader(title: String(localized: "Notes"))
                    TextEditor(text: $notes)
                        .font(Pulse.body)
                        .foregroundStyle(Pulse.text)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 64)
                        .padding(8)
                        .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous).strokeBorder(Pulse.fieldLine, lineWidth: 1))
                        .onChange(of: notes) { _, value in
                            // Showing the saved text isn't an edit.
                            guard value != (app.userMetadata[row.id]?.notes ?? "") else { return }
                            app.updateMetadata([row.id]) { $0.notes = value }
                        }
                        .accessibilityLabel(Text("Notes"))
                }
            }
            .padding(20)
        }
        .onAppear { notes = app.userMetadata[row.id]?.notes ?? "" }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Pulse.caption).foregroundStyle(Pulse.text3)
            Text(value).font(Pulse.mono(13)).foregroundStyle(Pulse.text).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(Pulse.line).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }
}

func rateNumber(_ rate: Int64) -> String {
    let text = TransferFormat.speed(rate, zeroAsDash: false)
    return String(text.prefix { $0.isNumber || $0 == "." || $0 == "," })
}

func rateUnit(_ rate: Int64) -> String {
    let text = TransferFormat.speed(rate, zeroAsDash: false)
    return String(text.drop { $0.isNumber || $0 == "." || $0 == "," }).trimmingCharacters(in: .whitespaces)
}

// MARK: - Activity

struct FocusActivityPane: View {
    let snapshot: TorrentSnapshot
    let model: InspectorModel

    var body: some View {
        let s = snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PaneHeader(title: String(localized: "Download"))
                RateSparkline(samples: model.rateHistory.map { Double($0.download) }).frame(height: 120)
                PaneHeader(title: String(localized: "Upload"))
                RateSparkline(samples: model.rateHistory.map { Double($0.upload) }, tint: Pulse.upload).frame(height: 80)
                InfoGrid {
                    InfoRow(String(localized: "Download"), TransferFormat.speed(s.downloadRate, zeroAsDash: false))
                    InfoRow(String(localized: "Upload"), TransferFormat.speed(s.uploadRate, zeroAsDash: false))
                    InfoRow(String(localized: "Limits"), "↓ \(TransferFormat.limit(s.downloadLimit))  ↑ \(TransferFormat.limit(s.uploadLimit))")
                    InfoRow(String(localized: "Connected"), "\(TransferFormat.seeds(s.connectedSeeds)), \(TransferFormat.peers(s.connectedPeers - s.connectedSeeds))")
                    InfoRow(String(localized: "Tracker reports"), "\(s.swarmSeeds.map(String.init) ?? "?") " + String(localized: "seeds") + ", \(s.swarmLeechers.map(String.init) ?? "?") " + String(localized: "leechers"))
                    InfoRow(String(localized: "Incoming"), s.hasIncomingConnections ? String(localized: "Peers have connected in") : String(localized: "None yet"))
                }
                if model.rateHistory.count < 3 {
                    Text(String(localized: "History builds up while this view is open.")).font(Pulse.small).foregroundStyle(Pulse.text3)
                }
            }
            .padding(20)
        }
    }
}

// MARK: - Peers

/// The swarm: a globe beside a sortable peer table.
struct FocusPeersPane: View {
    let snapshot: TorrentSnapshot
    let model: InspectorModel
    @State private var sortKey = PeerSortKey.download
    @State private var hoveredPeer: String?
    @State private var ascending = false

    enum PeerSortKey { case client, flags, download, upload, progress }

    var body: some View {
        let peers = sortedPeers
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 10) {
                DottedGlobe(peers: PeerLocator.shared.place(model.peers), onHover: { hoveredPeer = $0?.id })
                    .frame(width: 250, height: 250)
                LCDText(text: "\(snapshot.connectedPeers)", size: 36)
                Text(String(localized: "peers connected") + (snapshot.swarmLeechers.map { " · \($0 + (snapshot.swarmSeeds ?? 0)) " + String(localized: "known") } ?? ""))
                    .font(Pulse.caption).foregroundStyle(Pulse.text2)
                HStack(spacing: 12) {
                    FocusGlobeLegend(color: Pulse.green, text: String(localized: "sending to you"))
                    FocusGlobeLegend(color: Pulse.upload, text: String(localized: "you send"))
                }
                .font(Pulse.font(10.5)).foregroundStyle(Pulse.text2)
                Text(String(localized: "Drag to spin. Hover a dot to find its peer."))
                    .font(Pulse.font(10.5)).foregroundStyle(Pulse.text3).multilineTextAlignment(.center).frame(width: 220)
                PeerLocationCredit()
                Spacer()
            }
            .padding(20)
            Rectangle().fill(Pulse.line).frame(width: 1)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    SortHeaderButton(title: String(localized: "Client"), active: sortKey == .client, ascending: ascending) { sort(.client) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SortHeaderButton(title: String(localized: "Flags"), active: sortKey == .flags, ascending: ascending) { sort(.flags) }
                        .frame(width: 70, alignment: .trailing)
                    SortHeaderButton(title: String(localized: "Done"), active: sortKey == .progress, ascending: ascending) { sort(.progress) }
                        .frame(width: 52, alignment: .trailing)
                    SortHeaderButton(title: String(localized: "Down"), active: sortKey == .download, ascending: ascending) { sort(.download) }
                        .frame(width: 84, alignment: .trailing)
                    SortHeaderButton(title: String(localized: "Up"), active: sortKey == .upload, ascending: ascending) { sort(.upload) }
                        .frame(width: 84, alignment: .trailing)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .overlay(alignment: .bottom) { Rectangle().fill(Pulse.line).frame(height: 1) }
                if peers.isEmpty {
                    Text(String(localized: "No peers connected right now.")).font(Pulse.small).foregroundStyle(Pulse.text3).padding(30)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(peers) { peer in PeerRowView(peer: peer, highlighted: peer.endpoint == hoveredPeer) }
                        }
                    }
                }
            }
        }
    }

    private func sort(_ key: PeerSortKey) {
        if sortKey == key { ascending.toggle() } else { sortKey = key; ascending = key == .client || key == .flags }
    }

    private var sortedPeers: [PeerSnapshot] {
        let peers = model.peers
        let sorted: [PeerSnapshot]
        switch sortKey {
        case .client: sorted = peers.sorted { $0.client.localizedCaseInsensitiveCompare($1.client) == .orderedAscending }
        case .flags: sorted = peers.sorted { $0.flags < $1.flags }
        case .download: sorted = peers.sorted { $0.downloadRate < $1.downloadRate }
        case .upload: sorted = peers.sorted { $0.uploadRate < $1.uploadRate }
        case .progress: sorted = peers.sorted { $0.progress < $1.progress }
        }
        return ascending ? sorted : sorted.reversed()
    }
}

private struct PeerRowView: View {
    let peer: PeerSnapshot
    var highlighted = false
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(peer.client.isEmpty ? String(localized: "Unknown client") : peer.client).font(Pulse.small).foregroundStyle(Pulse.text).lineLimit(1)
                    if peer.isEncrypted { Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(Pulse.text3).accessibilityLabel(Text("Encrypted")) }
                    if peer.isIncoming { Image(systemName: "arrow.down.left").font(.system(size: 8)).foregroundStyle(Pulse.text3).accessibilityLabel(Text("Incoming connection")) }
                }
                Text(peer.endpoint).font(Pulse.mono(10)).foregroundStyle(Pulse.text3).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(peer.flags).font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3).frame(width: 70, alignment: .trailing)
                .pulseHelp(peer.flagDescriptions.joined(separator: "\n"))
            Text("\(Int(peer.progress * 100))%").frame(width: 52, alignment: .trailing).foregroundStyle(Pulse.text2)
            Text(peer.downloadRate > 0 ? TransferFormat.speed(peer.downloadRate) : "–").frame(width: 84, alignment: .trailing)
                .foregroundStyle(peer.downloadRate > 0 ? Pulse.green : Pulse.text3)
            Text(peer.uploadRate > 0 ? TransferFormat.speed(peer.uploadRate) : "–").frame(width: 84, alignment: .trailing)
                .foregroundStyle(peer.uploadRate > 0 ? Pulse.upload : Pulse.text3)
        }
        .font(Pulse.mono(11.5))
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(highlighted ? Pulse.green.opacity(0.1) : (hovered ? Pulse.hover : .clear))
        .overlay(alignment: .top) { Rectangle().fill(Pulse.line).frame(height: 1) }
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
    }
}
