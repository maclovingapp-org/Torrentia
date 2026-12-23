import QuickLookUI
import SwiftUI
import TorrentiaDomain

/// The library list: sortable columns, rows that run edge to edge, click / ⌘-click / ⇧-click
/// selection, keyboard navigation, a Pulse right-click menu, and Return to open the focus view.
struct TorrentListView: View {
    @Environment(AppModel.self) private var app
    @State private var anchor: TorrentID?
    @FocusState private var focused: Bool

    var body: some View {
        let rows = app.store.visibleRows
        let compact = app.settings.rowDensity == .compact
        VStack(spacing: 0) {
            ListHeader()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            TorrentRowView(row: row, compact: compact, selected: app.store.selection.contains(row.id),
                                           multi: app.store.selection.count > 1, labels: app.settings.labels)
                                .id(row.id)
                                .contentShape(Rectangle())
                                .gesture(TapGesture(count: 2).onEnded { open(row.id) })
                                .simultaneousGesture(TapGesture().modifiers(.command).onEnded { toggle(row.id) })
                                .simultaneousGesture(TapGesture().modifiers(.shift).onEnded { extend(to: row.id, rows: rows) })
                                .simultaneousGesture(TapGesture().onEnded {
                                    let flags = NSEvent.modifierFlags
                                    if !flags.contains(.command) && !flags.contains(.shift) { select(row.id) }
                                })
                                .pulseContextMenu(onOpen: {
                                    if !app.store.selection.contains(row.id) { select(row.id) }
                                }, items: { TorrentMenu.items(for: app.store.selectedIDs, app: app) })
                                .draggable(row.id.rawValue)
                        }
                    }
                    .padding(.bottom, 70)   // room for the selection bar
                }
                .scrollIndicators(.automatic)
                .onChange(of: app.store.selection) { _, selection in
                    if selection.count == 1, let id = selection.first { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.downArrow) { move(1, rows: rows); return .handled }
        .onKeyPress(.upArrow) { move(-1, rows: rows); return .handled }
        .onKeyPress(.return) {
            if let id = app.store.selection.first, app.store.selection.count == 1 { open(id) }
            return .handled
        }
        .onKeyPress(.space) {
            QuickLookCoordinator.shared.toggle(urls: app.store.selectedIDs.compactMap(app.contentURL))
            return .handled
        }
        .onKeyPress(.escape) {
            guard !app.store.selection.isEmpty else { return .ignored }
            app.store.selection = []
            return .handled
        }
        .onDeleteCommand { app.requestRemoval(deleteData: false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("torrentTable")
        .accessibilityLabel(Text("Torrents"))
    }

    private func select(_ id: TorrentID) { app.store.selection = [id]; anchor = id; focused = true }

    private func toggle(_ id: TorrentID) {
        if app.store.selection.contains(id) { app.store.selection.remove(id) } else { app.store.selection.insert(id) }
        anchor = id; focused = true
    }

    private func extend(to id: TorrentID, rows: [TorrentRow]) {
        guard let start = anchor.flatMap({ a in rows.firstIndex { $0.id == a } }), let end = rows.firstIndex(where: { $0.id == id }) else {
            select(id); return
        }
        app.store.selection = Set(rows[min(start, end)...max(start, end)].map(\.id))
        focused = true
    }

    private func move(_ delta: Int, rows: [TorrentRow]) {
        guard !rows.isEmpty else { return }
        let current = app.store.selection.count == 1 ? rows.firstIndex { $0.id == app.store.selection.first } : nil
        let next = current.map { min(rows.count - 1, max(0, $0 + delta)) } ?? (delta > 0 ? 0 : rows.count - 1)
        select(rows[next].id)
    }

    private func open(_ id: TorrentID) {
        app.store.selection = [id]
        app.isInspectorPresented = true
    }
}

/// The column header. Click a column to sort by it; click again to reverse.
private struct ListHeader: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            column(String(localized: "Name"), .name).frame(maxWidth: .infinity, alignment: .leading)
            column(String(localized: "Size"), .size, trailing: true).frame(width: 74, alignment: .trailing)
            column(String(localized: "Down"), .downloadSpeed, trailing: true).frame(width: 92, alignment: .trailing)
            column(String(localized: "Up"), .uploadSpeed, trailing: true).frame(width: 92, alignment: .trailing)
            column(String(localized: "Done"), .progress, trailing: true).frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Pulse.line).frame(height: 1) }
    }

    private func column(_ title: String, _ key: TorrentSortKey, trailing: Bool = false) -> some View {
        let sort = app.store.sort
        let active = sort.key == key
        return SortHeaderButton(title: title, active: active, ascending: sort.ascending) {
            if active {
                app.settings.sort = TorrentSortDescriptor(key: key, ascending: !sort.ascending)
            } else {
                // Names read A→Z first; numbers biggest first.
                app.settings.sort = TorrentSortDescriptor(key: key, ascending: key == .name)
            }
        }
    }
}

/// A column title that sorts. Shows ↕ on hover and a green ↓ or ↑ when it's the active column.
struct SortHeaderButton: View {
    let title: String
    let active: Bool
    let ascending: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).textCase(.uppercase)
                Text(active ? (ascending ? "↑" : "↓") : "↕")
                    .foregroundStyle(active ? Pulse.green : Pulse.text3)
                    .opacity(active || hovered ? 1 : 0)
            }
            .font(Pulse.mono(10, .medium))
            .tracking(1.1)
            .foregroundStyle(active || hovered ? Pulse.text : Pulse.text3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(Text(title))
        .accessibilityValue(active ? Text(ascending ? "Sorted ascending" : "Sorted descending") : Text(""))
        .accessibilityHint(Text("Sorts the list by this column"))
    }
}

/// One torrent: state dot, name, status line, dot progress when selected, speeds and percent.
struct TorrentRowView: View {
    let row: TorrentRow
    let compact: Bool
    let selected: Bool
    let multi: Bool
    let labels: [TorrentLabel]
    @State private var hovered = false

    var body: some View {
        let s = row.snapshot
        let style = StateStyle(s, stalled: row.isStalled)
        let rowLabels = labels.filter { row.labelIDs.contains($0.id) }
        HStack(alignment: compact ? .center : .top, spacing: 10) {
            if multi {
                PulseCheckboxMark(state: selected ? .on : .off).padding(.top, compact ? 0 : 2)
            }
            Circle()
                .fill(style.tint)
                .frame(width: 8, height: 8)
                .shadow(color: style.tint.opacity(0.9), radius: 4)
                .padding(.top, compact ? 0 : 5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.name)
                    .font(Pulse.body)
                    .foregroundStyle(Pulse.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .pulseNameHelp(s.name)
                if !compact {
                    HStack(spacing: 6) {
                        Text(StatusText.detail(s, stalled: row.isStalled))
                            .foregroundStyle(s.activity == .error ? Pulse.red : Pulse.text3)
                        ForEach(rowLabels) { label in
                            HStack(spacing: 4) {
                                Circle().fill(label.color.color).frame(width: 5, height: 5)
                                Text(label.name)
                            }
                            .foregroundStyle(Pulse.text3)
                        }
                        if s.isSequential { Image(systemName: "arrow.right.to.line").foregroundStyle(Pulse.text3).pulseHelp(String(localized: "Downloading in order")) }
                        if s.isForceStarted { Image(systemName: "bolt.fill").foregroundStyle(Pulse.amber).pulseHelp(String(localized: "Force-started (bypasses the queue)")) }
                    }
                    .font(Pulse.caption)
                    .lineLimit(1)
                    if selected && !multi {
                        PulseDotProgress(value: s.progress, tint: style.tint, count: 40).frame(maxWidth: 260).padding(.top, 3)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(s.hasMetadata ? TransferFormat.bytes(s.wantedBytes) : "–")
                .frame(width: 74, alignment: .trailing)
                .foregroundStyle(Pulse.text3)
            Text(s.downloadRate > 0 ? "↓ " + TransferFormat.speed(s.downloadRate) : "–")
                .frame(width: 92, alignment: .trailing)
                .foregroundStyle(s.downloadRate > 0 ? Pulse.green : Pulse.text3)
            Text(s.uploadRate > 0 ? "↑ " + TransferFormat.speed(s.uploadRate) : "–")
                .frame(width: 92, alignment: .trailing)
                .foregroundStyle(s.uploadRate > 0 ? Pulse.upload : Pulse.text3)
            Text(s.hasMetadata ? "\(Int((s.progress * 100).rounded(.down)))%" : "–")
                .frame(width: 56, alignment: .trailing)
                .foregroundStyle(Pulse.text2)
        }
        .font(Pulse.mono(12))
        .padding(.horizontal, 18)
        .padding(.vertical, compact ? 7 : 10)
        .background(background(style.tint))
        .overlay(alignment: .top) { Rectangle().fill(Pulse.line).frame(height: 1).opacity(selected ? 0 : 1) }
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(s.name))
        .accessibilityValue(Text("\(style.title), \(TransferFormat.percent(s.progress))"))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    @ViewBuilder private func background(_ tint: Color) -> some View {
        if selected && multi {
            Pulse.seeding.opacity(0.12)
        } else if selected {
            LinearGradient(colors: [tint.opacity(0.13), tint.opacity(0.04), .clear], startPoint: .leading, endPoint: .trailing)
        } else if hovered {
            Pulse.hover
        } else {
            Color.clear
        }
    }
}

/// Every action on one or more torrents, for right-click menus and the More button.
enum TorrentMenu {
    @MainActor
    static func items(for ids: [TorrentID], app: AppModel) -> [PulseMenuItem] {
        guard !ids.isEmpty else {
            return [PulseMenuItem(title: String(localized: "Open Torrent File…"), symbol: "doc.badge.plus", shortcut: "⌘O") { OpenPanels.chooseTorrents(app) },
                    PulseMenuItem(title: String(localized: "Add Magnet or URL…"), symbol: "link", shortcut: "⌘L") { app.presentedSheet = .addMagnet }]
        }
        var labels = app.settings.labels.map { label in
            PulseMenuItem(title: label.name, symbol: label.symbolName,
                          isChecked: ids.allSatisfy { app.store.rows[$0]?.labelIDs.contains(label.id) == true }) { app.setLabel(label.id, ids) }
        }
        labels.append(.divider)
        labels.append(PulseMenuItem(title: String(localized: "Remove All Labels"), symbol: "tag.slash") { app.setLabel(nil, ids) })
        var groups = [PulseMenuItem(title: String(localized: "None")) { app.setGroup(nil, ids) }]
        groups += app.settings.groups.map { group in PulseMenuItem(title: group.name) { app.setGroup(group.id, ids) } }
        return [
            PulseMenuItem(title: String(localized: "Start"), symbol: "play.fill", shortcut: "⌘R") { app.start(ids) },
            PulseMenuItem(title: String(localized: "Pause"), symbol: "pause.fill", shortcut: "⌘.") { app.pause(ids) },
            PulseMenuItem(title: String(localized: "Force Start"), symbol: "bolt") { app.forceStart(ids) },
            .divider,
            PulseMenuItem(title: String(localized: "Show Details"), symbol: "rectangle.portrait.on.rectangle.portrait", shortcut: "↩", isEnabled: ids.count == 1) {
                app.store.selection = Set(ids); app.isInspectorPresented = true
            },
            PulseMenuItem(title: String(localized: "Reveal in Finder"), symbol: "folder", shortcut: "⇧⌘R") { app.revealInFinder(ids) },
            PulseMenuItem(title: String(localized: "Move Data…"), symbol: "arrow.right.doc.on.clipboard") { app.presentedSheet = .moveData(ids) },
            PulseMenuItem(title: String(localized: "Locate Data…"), symbol: "magnifyingglass") { app.presentedSheet = .locateData(ids) },
            PulseMenuItem(title: String(localized: "Rename…"), symbol: "pencil",
                          isEnabled: ids.count == 1 && app.store.rows[ids[0]]?.snapshot.hasMetadata == true) {
                app.presentedSheet = .renameTorrent(ids[0])
            },
            .divider,
            PulseMenuItem(title: String(localized: "Label"), symbol: "tag", children: labels),
            PulseMenuItem(title: String(localized: "Queue"), symbol: "list.number", children: [
                PulseMenuItem(title: String(localized: "Move to Top")) { app.moveInQueue(.top, ids) },
                PulseMenuItem(title: String(localized: "Move Up")) { app.moveInQueue(.up, ids) },
                PulseMenuItem(title: String(localized: "Move Down")) { app.moveInQueue(.down, ids) },
                PulseMenuItem(title: String(localized: "Move to Bottom")) { app.moveInQueue(.bottom, ids) },
            ]),
            PulseMenuItem(title: String(localized: "Bandwidth Group"), symbol: "speedometer", children: groups),
            PulseMenuItem(title: String(localized: "Priority"), symbol: "arrow.up.arrow.down", children: BandwidthPriority.allCases.reversed().map { p in
                PulseMenuItem(title: p.title, isChecked: ids.allSatisfy { (app.userMetadata[$0]?.bandwidthPriority ?? .normal) == p }) {
                    app.setBandwidthPriority(p, ids)
                }
            }),
            PulseMenuItem(title: String(localized: "Download Order"), symbol: "arrow.right.to.line", children: [
                PulseMenuItem(title: String(localized: "In Order (Sequential)")) { app.setSequential(true, ids) },
                PulseMenuItem(title: String(localized: "Rarest First (Default)")) { app.setSequential(false, ids) },
            ]),
            PulseMenuItem(title: String(localized: "Verify Local Data"), symbol: "checkmark.shield") { app.verify(ids) },
            PulseMenuItem(title: String(localized: "Ask Trackers for More Peers"), symbol: "antenna.radiowaves.left.and.right") { app.reannounce(ids) },
            .divider,
            PulseMenuItem(title: ids.count == 1 ? String(localized: "Copy Name") : String(localized: "Copy Names"), symbol: "doc.on.doc") { app.copyNames(ids) },
            PulseMenuItem(title: String(localized: "Copy Magnet Link"), symbol: "link", shortcut: "⇧⌘C") { app.copyMagnetLinks(ids) },
            PulseMenuItem(title: String(localized: "Copy Info Hash"), symbol: "number") { app.copyInfoHashes(ids) },
            PulseMenuItem(title: ids.count == 1 ? String(localized: "Save Torrent File As…") : String(localized: "Save Torrent Files…"),
                          symbol: "square.and.arrow.down",
                          isEnabled: ids.contains { app.store.rows[$0]?.snapshot.hasMetadata == true }) { app.exportTorrentFiles(ids) },
            .divider,
            PulseMenuItem(title: String(localized: "Remove from Torrentia…"), symbol: "minus.circle", shortcut: "⌘⌫", role: .destructive) { app.requestRemoval(deleteData: false, ids) },
            PulseMenuItem(title: String(localized: "Remove and Move Data to Trash…"), symbol: "trash", role: .destructive) { app.requestRemoval(deleteData: true, ids) },
        ]
    }
}

/// The floating bar shown while torrents are selected, so the common actions are one click away.
/// One torrent gets the action that fits its state (Pause or Resume), Details and Reveal; several
/// get Resume, Pause and Move.
struct SelectionBar: View {
    @Environment(AppModel.self) private var app
    @State private var showLabels = false
    @State private var showMore = false

    var body: some View {
        let ids = app.store.selectedIDs
        let totals = app.store.selectionTotals
        let single = ids.count == 1 ? app.store.rows[ids[0]]?.snapshot : nil
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: 4) {
            HStack(spacing: 10) {
                LCDText(text: "\(ids.count)", size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "selected")).font(Pulse.font(12.5, .medium))
                    Text(single != nil ? TransferFormat.bytes(totals.size)
                         : "\(TransferFormat.bytes(totals.size)) · \(totals.active) " + String(localized: "active"))
                        .font(Pulse.font(10.5)).foregroundStyle(Pulse.text2)
                }
            }
            .padding(.leading, 8).padding(.trailing, 12)
            divider
            if let single {
                if single.isPaused {
                    barButton(String(localized: "Resume"), "play.fill") { app.start(ids) }
                } else {
                    barButton(String(localized: "Pause"), "pause.fill") { app.pause(ids) }
                }
                barButton(String(localized: "Details"), "rectangle.portrait.on.rectangle.portrait") { app.isInspectorPresented = true }
                barButton(String(localized: "Reveal"), "folder") { app.revealInFinder(ids) }
            } else {
                barButton(String(localized: "Resume"), "play.fill") { app.start(ids) }
                barButton(String(localized: "Pause"), "pause.fill") { app.pause(ids) }
            }
            barButton(String(localized: "Label"), "tag") { showLabels.toggle() }
                .pulseMenu(isPresented: $showLabels) {
                    TorrentMenu.items(for: ids, app: app).first { $0.title == String(localized: "Label") }?.children ?? []
                }
            if single == nil {
                barButton(String(localized: "Move…"), "arrow.right.doc.on.clipboard") { app.presentedSheet = .moveData(ids) }
            }
            barButton(String(localized: "More"), "ellipsis") { showMore.toggle() }
                .pulseMenu(isPresented: $showMore) { TorrentMenu.items(for: ids, app: app) }
            divider
            Button { app.requestRemoval(deleteData: false, ids) } label: {
                Label(String(localized: "Remove"), systemImage: "trash").labelStyle(.titleAndIcon)
            }
            .buttonStyle(SelectionBarButtonStyle(destructive: true))
            Button { app.store.selection = [] } label: {
                HStack(spacing: 6) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    Text("esc").font(Pulse.mono(9.5)).foregroundStyle(Pulse.text3)
                }
            }
            .buttonStyle(SelectionBarButtonStyle(boxed: true))
            .accessibilityLabel(Text("Clear selection"))
        }
        .font(Pulse.small)
        .padding(6)
        .background {
            ZStack {
                Pulse.card
                RadialGradient(colors: [Pulse.seeding.opacity(0.2), .clear], center: UnitPoint(x: 0.5, y: -0.4), startRadius: 0, endRadius: 260)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 26, y: 14)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(ids.count) selected"))
        .accessibilityIdentifier(ids.count > 1 ? "inspector.multiselection" : "selectionBar")
    }

    private var divider: some View { Rectangle().fill(Pulse.line2).frame(width: 1, height: 26).padding(.horizontal, 4) }

    private func barButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol).labelStyle(.titleAndIcon) }
            .buttonStyle(SelectionBarButtonStyle())
    }
}

private struct SelectionBarButtonStyle: ButtonStyle {
    var destructive = false
    var boxed = false

    func makeBody(configuration: Configuration) -> some View {
        SelectionBarButtonBody(configuration: configuration, destructive: destructive, boxed: boxed)
    }

    private struct SelectionBarButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let destructive: Bool
        let boxed: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(destructive ? Pulse.red : (hovered ? Pulse.text : Pulse.text.opacity(0.9)))
                .padding(.horizontal, 11)
                .frame(minHeight: 32)
                .background((destructive ? Pulse.red.opacity(hovered ? 0.16 : 0) : (hovered || boxed ? Pulse.hover.opacity(boxed && !hovered ? 1 : 1.6) : .clear)),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    if boxed { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Pulse.line2, lineWidth: 1) }
                }
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .opacity(configuration.isPressed ? 0.8 : 1)
        }
    }
}

/// Space-bar Quick Look for torrent content.
@MainActor
final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLookCoordinator()
    private var urls: [URL] = []

    func toggle(urls: [URL]) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.orderOut(nil); return }
        self.urls = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !self.urls.isEmpty else { NSSound.beep(); return }
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { urls[index] as NSURL }
    }
}
