import AppKit
import SwiftUI
import TorrentiaDomain

// MARK: - Files

/// Column widths shared by the Files header and rows.
private enum FileColumns {
    static let availability: CGFloat = 14
    static let size: CGFloat = 76
    static let progress: CGFloat = 136
    static let priority: CGFloat = 84
    static let spacing: CGFloat = 10
    /// Chevron, checkbox and icon before the name, with their spacing.
    static let nameInset: CGFloat = 14 + 6 + 20 + 6 + 16 + 6
}

struct FilesPane: View {
    @Environment(AppModel.self) private var app
    let row: TorrentRow
    let model: InspectorModel
    @State private var renaming: FileStatus?
    @State private var selection = Set<FileTreeNode.ID>()
    @State private var sortKey: SortKey = .name
    @State private var ascending = true
    @State private var showActions = false
    @FocusState private var listFocused: Bool

    enum SortKey { case name, size, progress, priority }

    var body: some View {
        if let tree = model.fileTree {
            let byIndex = Dictionary(uniqueKeysWithValues: model.files.map { ($0.index, $0) })
            let rows = tree.visibleNodes(sortedBy: comparator(byIndex))
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    PulseTextField(prompt: String(localized: "Filter files"),
                                   text: Binding(get: { tree.search }, set: { tree.search = $0 }),
                                   icon: "magnifyingglass", clearOnEscape: true)
                        .frame(width: 260)
                        .accessibilityIdentifier("files.search")
                    Spacer(minLength: 8)
                    Text(summary(tree, byIndex))
                        .font(Pulse.small).foregroundStyle(Pulse.text2).lineLimit(1)
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)

                header
                if rows.isEmpty {
                    Text(String(localized: "No files match “\(tree.search)”."))
                        .font(Pulse.small).foregroundStyle(Pulse.text3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { node in fileRow(node, tree: tree, byIndex: byIndex) }
                        }
                        .overlay(alignment: .bottom) { Rectangle().fill(Pulse.line).frame(height: 1) }
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .focused($listFocused)
                    .onKeyPress(.space) {
                        let urls = selectedNodes(tree).flatMap(\.fileIndexes).compactMap { byIndex[$0] }.map { fileURL($0) }
                        QuickLookCoordinator.shared.toggle(urls: urls)
                        return .handled
                    }
                    .accessibilityIdentifier("files.list")
                }
                footer(tree, byIndex)
            }
            .pulseSheet(item: $renaming) { file in
                RenameModal(originalName: PartSuffix.removing(from: file.name)) { sanitized in rename(file, to: sanitized) }
            }
        } else {
            PulseEmptyState(title: String(localized: "Waiting for Metadata"),
                            message: String(localized: "The file list appears once peers send this torrent’s metadata."),
                            symbol: "doc.questionmark") { EmptyView() }
        }
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(spacing: FileColumns.spacing) {
            SortHeaderButton(title: String(localized: "Name"), active: sortKey == .name, ascending: ascending) { sort(.name) }
                .padding(.leading, FileColumns.nameInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: FileColumns.availability, height: 1)
            SortHeaderButton(title: String(localized: "Size"), active: sortKey == .size, ascending: ascending) { sort(.size) }
                .frame(width: FileColumns.size, alignment: .trailing)
            SortHeaderButton(title: String(localized: "Progress"), active: sortKey == .progress, ascending: ascending) { sort(.progress) }
                .frame(width: FileColumns.progress, alignment: .leading)
            SortHeaderButton(title: String(localized: "Priority"), active: sortKey == .priority, ascending: ascending) { sort(.priority) }
                .frame(width: FileColumns.priority, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func footer(_ tree: FileTreeModel, _ byIndex: [Int: FileStatus]) -> some View {
        let allFiles = tree.nodes.filter { !$0.isFolder }
        let allExpanded = tree.nodes.filter(\.isFolder).allSatisfy { tree.expanded.contains($0.id) }
        return HStack(spacing: 8) {
            if tree.hasFolders {
                Button(allExpanded ? String(localized: "Collapse All") : String(localized: "Expand All")) {
                    if allExpanded { tree.collapseAll() } else { tree.expandAll() }
                }
            }
            Button(String(localized: "Select All")) {
                setPriority(.normal, nodes: allFiles.filter { node in node.fileIndexes.contains { byIndex[$0]?.priority == .skip } })
            }
            Button(String(localized: "Select None")) { setPriority(.skip, nodes: allFiles) }
            Button { showActions.toggle() } label: { Image(systemName: "ellipsis") }
                .buttonStyle(PulseIconButtonStyle(size: 28))
                .accessibilityLabel(Text("File actions"))
                .accessibilityIdentifier("files.actions")
                .pulseHelp(String(localized: "Set the priority of the selected files"))
                .pulseMenu(isPresented: $showActions) { actionItems(tree) }
            Spacer(minLength: 12)
            Text(String(localized: "Double-click a finished file to open it · Space to preview"))
                .font(Pulse.caption).foregroundStyle(Pulse.text3).lineLimit(1)
        }
        .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func actionItems(_ tree: FileTreeModel) -> [PulseMenuItem] {
        let selected = selectedNodes(tree)
        return FilePriority.allCases.reversed().map { p in
            PulseMenuItem(title: String(localized: "Set Selected to \(p.displayName)"), symbol: p.symbolName,
                          isEnabled: !selected.isEmpty, action: { setPriority(p, nodes: selected) })
        }
    }

    // MARK: Rows

    private func fileRow(_ node: FileTreeNode, tree: FileTreeModel, byIndex: [Int: FileStatus]) -> some View {
        let files = node.fileIndexes.compactMap { byIndex[$0] }
        return FileTreeRow(node: node, isExpanded: tree.expanded.contains(node.id), selection: state(node, byIndex),
                           showsDisclosure: tree.search.isEmpty, isSelected: selection.contains(node.id),
                           onToggleExpand: { tree.toggle(node) },
                           onToggleSelection: { on in setPriority(on ? .normal : .skip, nodes: [node]) }) {
            FileColumnsView(node: node, files: files) { p in setPriority(p, nodes: [node]) }
        }
        .onTapGesture(count: 2) { open(node, files: files, tree: tree) }
        .simultaneousGesture(TapGesture().onEnded { select(node) })
        .pulseContextMenu(onOpen: { if !selection.contains(node.id) { selection = [node.id] } },
                          items: { menuItems(node, files: files) })
    }

    private func select(_ node: FileTreeNode) {
        listFocused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) || flags.contains(.shift) {
            if selection.contains(node.id) { selection.remove(node.id) } else { selection.insert(node.id) }
        } else {
            selection = [node.id]
        }
    }

    private func open(_ node: FileTreeNode, files: [FileStatus], tree: FileTreeModel) {
        if node.isFolder { tree.toggle(node); return }
        guard let file = files.first, file.isComplete else { return }
        let url = fileURL(file)
        Task { await app.bookmarks.accessCovering(path: url.path); NSWorkspace.shared.open(url) }
    }

    private func menuItems(_ node: FileTreeNode, files: [FileStatus]) -> [PulseMenuItem] {
        var items: [PulseMenuItem] = []
        if let file = files.first, !node.isFolder {
            let url = fileURL(file)
            if PlayerController.capability(forExtension: (PartSuffix.removing(from: url.path) as NSString).pathExtension) == .streamable {
                items.append(PulseMenuItem(title: file.isComplete ? String(localized: "Play") : String(localized: "Preview While Downloading"),
                                           symbol: "play.rectangle", action: {
                    Task { await app.player.play(torrent: row.id, file: file) }
                }))
            }
            items.append(PulseMenuItem(title: String(localized: "Quick Look"), symbol: "eye", shortcut: "Space",
                                       isEnabled: file.isComplete, action: { QuickLookCoordinator.shared.toggle(urls: [url]) }))
            items.append(PulseMenuItem(title: String(localized: "Open"), symbol: "arrow.up.forward.app", isEnabled: file.isComplete, action: {
                Task { await app.bookmarks.accessCovering(path: url.path); NSWorkspace.shared.open(url) }
            }))
            items.append(PulseMenuItem(title: String(localized: "Reveal in Finder"), symbol: "folder", action: {
                Task {
                    await app.bookmarks.accessCovering(path: url.path)
                    NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()])
                }
            }))
            items.append(PulseMenuItem(title: String(localized: "Rename…"), symbol: "pencil", action: { renaming = file }))
            items.append(.divider)
        }
        let current = Set(files.map(\.priority))
        items.append(PulseMenuItem(title: String(localized: "Priority"), symbol: "arrow.up.arrow.down",
                                   children: FilePriority.allCases.reversed().map { p in
            PulseMenuItem(title: p.displayName, isChecked: current == [p], action: { setPriority(p, nodes: [node]) })
        }))
        return items
    }

    // MARK: Data

    private func selectedNodes(_ tree: FileTreeModel) -> [FileTreeNode] { tree.nodes.filter { selection.contains($0.id) } }

    private func state(_ node: FileTreeNode, _ byIndex: [Int: FileStatus]) -> SelectionState {
        let wanted = node.fileIndexes.filter { (byIndex[$0]?.priority ?? .normal).isWanted }.count
        if wanted == 0 { return .off }
        return wanted == node.fileIndexes.count ? .on : .mixed
    }

    private func summary(_ tree: FileTreeModel, _ byIndex: [Int: FileStatus]) -> String {
        let files = tree.nodes.filter { !$0.isFolder }
        let wanted = files.filter { node in node.fileIndexes.allSatisfy { (byIndex[$0]?.priority ?? .normal).isWanted } }
        let bytes = wanted.reduce(Int64(0)) { $0 + $1.size }
        return String(localized: "\(TransferFormat.count(wanted.count)) of \(TransferFormat.count(files.count)) files · \(TransferFormat.bytes(bytes)) selected")
    }

    private func sort(_ key: SortKey) {
        if sortKey == key { ascending.toggle() } else { sortKey = key; ascending = key == .name }
    }

    /// Nil keeps the tree's own name order (folders first).
    private func comparator(_ byIndex: [Int: FileStatus]) -> ((FileTreeNode, FileTreeNode) -> Bool)? {
        if sortKey == .name && ascending { return nil }
        let ascending = ascending
        func ordered<T: Comparable>(_ a: T, _ b: T, _ tie: () -> Bool) -> Bool {
            a == b ? tie() : (ascending ? a < b : a > b)
        }
        let byName: (FileTreeNode, FileTreeNode) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        switch sortKey {
        case .name:
            return { a, b in a.isFolder != b.isFolder ? a.isFolder : byName(b, a) }
        case .size:
            return { a, b in ordered(a.size, b.size) { byName(a, b) } }
        case .progress:
            let progress: (FileTreeNode) -> Double = { node in
                let files = node.fileIndexes.compactMap { byIndex[$0] }
                let size = files.reduce(Int64(0)) { $0 + $1.size }
                return size > 0 ? Double(files.reduce(Int64(0)) { $0 + $1.downloaded }) / Double(size) : 0
            }
            return { a, b in ordered(progress(a), progress(b)) { byName(a, b) } }
        case .priority:
            let priority: (FileTreeNode) -> Int = { node in
                node.fileIndexes.compactMap { byIndex[$0]?.priority.rawValue }.max() ?? FilePriority.normal.rawValue
            }
            return { a, b in ordered(priority(a), priority(b)) { byName(a, b) } }
        }
    }

    private func setPriority(_ priority: FilePriority, nodes: [FileTreeNode]) {
        let indexes = IndexSet(nodes.flatMap(\.fileIndexes))
        guard !indexes.isEmpty else { return }
        app.setFilePriority(row.id, indexes: indexes, priority: priority)
        model.reload(app: app)
    }

    private func rename(_ file: FileStatus, to sanitized: String) {
        let parent = (file.path as NSString).deletingLastPathComponent
        let name = PartSuffix.has(file.path) ? PartSuffix.adding(to: sanitized) : sanitized
        let target = parent.isEmpty ? name : parent + "/" + name
        Task { await app.engine.renameFile(row.id, index: file.index, to: target); model.reload(app: app) }
    }

    private func fileURL(_ file: FileStatus) -> URL {
        URL(fileURLWithPath: row.snapshot.savePath).appendingPathComponent(file.path)
    }
}

/// Size, dot progress and priority for one file or folder row.
private struct FileColumnsView: View {
    let node: FileTreeNode
    let files: [FileStatus]
    let onPriority: (FilePriority) -> Void

    var body: some View {
        let size = files.isEmpty ? node.size : files.reduce(Int64(0)) { $0 + $1.size }
        let done = files.reduce(Int64(0)) { $0 + $1.downloaded }
        let progress = size > 0 ? min(1, Double(done) / Double(size)) : 0
        let availability = files.compactMap(\.availability).min()
        let priorities = Set(files.map(\.priority))
        let skipped = !files.isEmpty && priorities == [.skip]
        HStack(spacing: FileColumns.spacing) {
            Group {
                if let availability, progress < 1, availability < 1, !skipped {
                    Image(systemName: "person.2.slash")
                        .font(.system(size: 10))
                        .foregroundStyle(Pulse.amber)
                        .pulseHelp(String(localized: "Some pieces aren’t available from connected peers (availability \(TransferFormat.ratio(availability)))."))
                        .accessibilityLabel(Text("Low availability \(TransferFormat.ratio(availability))"))
                } else {
                    Color.clear
                }
            }
            .frame(width: FileColumns.availability)
            Text(TransferFormat.bytes(size))
                .font(Pulse.mono(11.5)).foregroundStyle(Pulse.text2)
                .lineLimit(1)
                .frame(width: FileColumns.size, alignment: .trailing)
            HStack(spacing: 8) {
                if skipped {
                    Text(String(localized: "Skipped")).font(Pulse.caption).foregroundStyle(Pulse.text3)
                    Spacer(minLength: 0)
                } else {
                    PulseDotProgress(value: progress, tint: progress >= 1 ? Pulse.green : Pulse.downloading, count: 18, dot: 4)
                        .frame(width: 90)
                    Text(progress >= 1 ? String(localized: "Done") : "\(Int(progress * 100))%")
                        .font(Pulse.mono(10.5))
                        .foregroundStyle(progress >= 1 ? Pulse.green : Pulse.text3)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .frame(width: FileColumns.progress, alignment: .leading)
            FilePriorityChip(priority: priorities.count == 1 ? priorities.first : (files.isEmpty ? .normal : nil), onChange: onPriority)
                .frame(width: FileColumns.priority, alignment: .leading)
        }
        .opacity(skipped ? 0.6 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityValue(Text("\(TransferFormat.percent(progress)) of \(TransferFormat.bytes(size))"))
    }
}

/// The Pulse modal for renaming a file or a whole torrent.
struct RenameModal: View {
    let originalName: String
    var title = String(localized: "Rename File")
    var subtitle = String(localized: "The file is renamed on disk and in the torrent.")
    let onRename: (String) -> Void
    @State private var name: String
    @Environment(\.pulseDismiss) private var dismiss

    init(originalName: String, title: String? = nil, subtitle: String? = nil, onRename: @escaping (String) -> Void) {
        self.originalName = originalName
        if let title { self.title = title }
        if let subtitle { self.subtitle = subtitle }
        self.onRename = onRename
        _name = State(initialValue: originalName)
    }

    var body: some View {
        let (sanitized, issues) = PathSanitizer.sanitizeComponent(name)
        let canRename = !sanitized.isEmpty && !issues.contains(.traversal) && sanitized != originalName
        PulseModalCard(width: 420) {
            VStack(alignment: .leading, spacing: 16) {
                PulseModalHeader(title: title, subtitle: subtitle)
                PulseTextField(prompt: String(localized: "Name"), text: $name, onSubmit: { if canRename { commit(sanitized) } })
                    .accessibilityLabel(Text("Name"))
                if !issues.isEmpty || sanitized != name {
                    Text(String(localized: "Will be saved as “\(sanitized)”."))
                        .font(Pulse.small).foregroundStyle(Pulse.amber)
                }
                PulseModalFooter {
                    Button(String(localized: "Cancel")) { dismiss() }
                        .buttonStyle(.pulse)
                    Button(String(localized: "Rename")) { commit(sanitized) }
                        .buttonStyle(.pulsePrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canRename)
                }
            }
        }
    }

    private func commit(_ sanitized: String) {
        onRename(sanitized)
        dismiss()
    }
}

// MARK: - Trackers

struct TrackersPane: View {
    @Environment(AppModel.self) private var app
    let row: TorrentRow
    let model: InspectorModel
    @State private var sortKey: SortKey = .tier
    @State private var ascending = true

    enum SortKey { case host, tier, seeds, peers, next }

    private enum Col {
        static let tier: CGFloat = 44
        static let seeds: CGFloat = 60
        static let peers: CGFloat = 60
        static let next: CGFloat = 104
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(summary).font(Pulse.small).foregroundStyle(Pulse.text2).lineLimit(1)
                Spacer(minLength: 8)
                Button(String(localized: "Reannounce")) { app.reannounce([row.id]) }
                    .pulseHelp(String(localized: "Ask every tracker for more peers now"))
                Button(String(localized: "Edit Trackers…")) { app.presentedSheet = .editTrackers(row.id) }
                    .accessibilityIdentifier("trackers.edit")
            }
            .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)

            if model.trackers.isEmpty && model.webSeeds.isEmpty {
                PulseEmptyState(title: String(localized: "No Trackers"),
                                message: row.snapshot.isPrivate ? String(localized: "Private torrents need a tracker.")
                                    : String(localized: "This torrent finds peers through DHT and peer exchange."),
                                symbol: "antenna.radiowaves.left.and.right.slash") { EmptyView() }
            } else {
                header
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sortedTrackers) { tracker in
                            TrackerRowView(tracker: tracker)
                                .pulseContextMenu { menuItems(tracker) }
                        }
                        if !model.webSeeds.isEmpty {
                            Text(String(localized: "Web Seeds"))
                                .pulseLabelStyle()
                                .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 8)
                                .overlay(alignment: .top) { Rectangle().fill(Pulse.line).frame(height: 1) }
                                .accessibilityAddTraits(.isHeader)
                            ForEach(model.webSeeds, id: \.self) { seed in WebSeedRow(url: Redactor(maskIPAddresses: false).redact(seed)) }
                        }
                    }
                    .overlay(alignment: .bottom) { Rectangle().fill(Pulse.line).frame(height: 1) }
                }
                .accessibilityIdentifier("trackers.list")
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            SortHeaderButton(title: String(localized: "Tracker"), active: sortKey == .host, ascending: ascending) { sort(.host) }
                .padding(.leading, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            SortHeaderButton(title: String(localized: "Tier"), active: sortKey == .tier, ascending: ascending) { sort(.tier) }
                .frame(width: Col.tier, alignment: .trailing)
            SortHeaderButton(title: String(localized: "Seeds"), active: sortKey == .seeds, ascending: ascending) { sort(.seeds) }
                .frame(width: Col.seeds, alignment: .trailing)
            SortHeaderButton(title: String(localized: "Peers"), active: sortKey == .peers, ascending: ascending) { sort(.peers) }
                .frame(width: Col.peers, alignment: .trailing)
            SortHeaderButton(title: String(localized: "Next"), active: sortKey == .next, ascending: ascending) { sort(.next) }
                .frame(width: Col.next, alignment: .trailing)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var summary: String {
        let working = model.trackers.filter { $0.state == .working }.count
        return String(localized: "\(working) of \(model.trackers.count) trackers working")
    }

    private func sort(_ key: SortKey) {
        if sortKey == key { ascending.toggle() } else { sortKey = key; ascending = key == .host || key == .tier || key == .next }
    }

    private var sortedTrackers: [TrackerStatus] {
        let list = model.trackers
        let sorted: [TrackerStatus]
        switch sortKey {
        case .host: sorted = list.sorted { $0.host.localizedCaseInsensitiveCompare($1.host) == .orderedAscending }
        case .tier: sorted = list.sorted { ($0.tier, $0.host) < ($1.tier, $1.host) }
        case .seeds: sorted = list.sorted { ($0.seeders ?? -1) < ($1.seeders ?? -1) }
        case .peers: sorted = list.sorted { ($0.leechers ?? -1) < ($1.leechers ?? -1) }
        case .next: sorted = list.sorted { ($0.nextAnnounce ?? .distantFuture) < ($1.nextAnnounce ?? .distantFuture) }
        }
        return ascending ? sorted : sorted.reversed()
    }

    private func menuItems(_ tracker: TrackerStatus) -> [PulseMenuItem] {
        [
            PulseMenuItem(title: String(localized: "Copy Tracker Address"), symbol: "doc.on.doc", action: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tracker.url, forType: .string)
            }),
            PulseMenuItem(title: String(localized: "Reannounce"), symbol: "arrow.clockwise", action: { app.reannounce([row.id]) }),
            .divider,
            PulseMenuItem(title: String(localized: "Edit Trackers…"), symbol: "pencil", action: { app.presentedSheet = .editTrackers(row.id) }),
        ]
    }

    fileprivate struct TrackerRowView: View {
        let tracker: TrackerStatus
        @State private var hovered = false

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(tint).frame(width: 7, height: 7)
                        .shadow(color: tracker.state == .working ? tint.opacity(0.6) : .clear, radius: 3)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(tracker.host).font(Pulse.small).foregroundStyle(Pulse.text).lineLimit(1)
                            Text(stateText).font(Pulse.caption).foregroundStyle(stateColor)
                        }
                        if let message = tracker.message, !message.isEmpty {
                            Text(message).font(Pulse.caption).foregroundStyle(tracker.state == .error ? Pulse.red : Pulse.text3).lineLimit(2)
                        }
                        Text(Redactor(maskIPAddresses: false).redact(tracker.url))
                            .font(Pulse.mono(10)).foregroundStyle(Pulse.text3)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(tracker.tier + 1)").frame(width: Col.tier, alignment: .trailing).foregroundStyle(Pulse.text2)
                Text(tracker.seeders.map { TransferFormat.count($0) } ?? "–").frame(width: Col.seeds, alignment: .trailing)
                    .foregroundStyle(tracker.seeders == nil ? Pulse.text3 : Pulse.text2)
                Text(tracker.leechers.map { TransferFormat.count($0) } ?? "–").frame(width: Col.peers, alignment: .trailing)
                    .foregroundStyle(tracker.leechers == nil ? Pulse.text3 : Pulse.text2)
                Group {
                    if let next = tracker.nextAnnounce, next > .now {
                        Text(next, style: .relative)
                    } else {
                        Text("–")
                    }
                }
                .frame(width: Col.next, alignment: .trailing)
                .foregroundStyle(Pulse.text3)
                .lineLimit(1)
            }
            .font(Pulse.mono(11.5))
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(hovered ? Pulse.hover : .clear)
            .overlay(alignment: .top) { Rectangle().fill(Pulse.line).frame(height: 1) }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .accessibilityElement(children: .combine)
        }

        private var tint: Color {
            switch tracker.state {
            case .working: Pulse.green
            case .updating: Pulse.amber
            case .error: Pulse.red
            case .notContacted, .disabled: Pulse.text3
            }
        }
        private var stateColor: Color {
            switch tracker.state {
            case .working: Pulse.green
            case .updating: Pulse.amber
            case .error: Pulse.red
            case .notContacted, .disabled: Pulse.text3
            }
        }
        private var stateText: String {
            switch tracker.state {
            case .working: String(localized: "Working")
            case .updating: String(localized: "Announcing…")
            case .notContacted: String(localized: "Not contacted")
            case .error: String(localized: "Error")
            case .disabled: String(localized: "Disabled")
            }
        }
    }

    fileprivate struct WebSeedRow: View {
        let url: String
        @State private var hovered = false

        var body: some View {
            HStack(spacing: 8) {
                Image(systemName: "globe").font(.system(size: 10)).foregroundStyle(Pulse.text3).accessibilityHidden(true)
                Text(url).font(Pulse.mono(11)).foregroundStyle(Pulse.text2).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(hovered ? Pulse.hover : .clear)
            .overlay(alignment: .top) { Rectangle().fill(Pulse.line).frame(height: 1) }
            .onHover { hovered = $0 }
            .pulseContextMenu {
                [PulseMenuItem(title: String(localized: "Copy Address"), symbol: "doc.on.doc", action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url, forType: .string)
                })]
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Pieces

struct PiecesPane: View {
    @Environment(AppModel.self) private var app
    let row: TorrentRow
    let model: InspectorModel
    @State private var mapWidth: CGFloat = 480

    var body: some View {
        if let map = model.pieces {
            let playback = playbackRange()
            let s = model.snapshot(for: row)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .bottom, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(String(localized: "Pieces")).pulseLabelStyle()
                            HStack(alignment: .lastTextBaseline, spacing: 8) {
                                LCDText(text: "\(map.haveCount)", size: 24, color: Pulse.text)
                                Text(String(localized: "of \(TransferFormat.count(map.count)) · \(TransferFormat.pieceSize(row.snapshot.pieceLength)) each"))
                                    .font(Pulse.mono(12)).foregroundStyle(Pulse.text2)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        Spacer(minLength: 12)
                        PieceLegend(showsPlayback: playback != nil)
                    }
                    PieceMapView(map: map, highlight: playback)
                        .frame(height: PieceMapView.height(for: map.count, width: mapWidth))
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { mapWidth = $0 }
                        .accessibilityLabel(Text("Piece map"))
                        .accessibilityValue(Text("\(map.haveCount) of \(map.count) pieces downloaded"))
                    HStack(spacing: 12) {
                        statBox(String(localized: "Availability"),
                                value: s.distributedCopies.map { String(localized: "\(TransferFormat.ratio($0)) copies") } ?? "–",
                                note: String(localized: "Full copies among connected peers"))
                        let counts = rareCounts(map)
                        statBox(String(localized: "Rare pieces"), value: TransferFormat.count(counts.rare),
                                note: counts.unavailable == 0 ? String(localized: "Only one connected peer has these")
                                    : String(localized: "\(TransferFormat.count(counts.unavailable)) more no connected peer has"))
                        statBox(String(localized: "Download order"),
                                value: s.isSequential ? String(localized: "In order") : String(localized: "Rarest first"),
                                note: String(localized: "Change it in Options"), mono: false)
                    }
                }
                .padding(18)
            }
        } else {
            PulseEmptyState(title: String(localized: "No Piece Information Yet"),
                            message: String(localized: "Pieces appear once the torrent’s metadata is known."),
                            symbol: "circle.grid.3x3") { EmptyView() }
        }
    }

    private func statBox(_ title: String, value: String, note: String, mono: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).pulseLabelStyle()
            Text(value).font(mono ? Pulse.mono(14, .medium) : Pulse.font(14)).foregroundStyle(Pulse.text).lineLimit(1)
            Text(note).font(Pulse.caption).foregroundStyle(Pulse.text3).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous).strokeBorder(Pulse.line, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    /// Missing pieces only one connected peer has, and those no connected peer has.
    private func rareCounts(_ map: PieceMap) -> (rare: Int, unavailable: Int) {
        var rare = 0, unavailable = 0
        for i in 0..<map.count where map.states[i] != PieceMap.State.have.rawValue {
            if map.states[i] == PieceMap.State.unavailable.rawValue { unavailable += 1 }
            else if i < map.availability.count, map.availability[i] == 1 { rare += 1 }
        }
        return (rare, unavailable)
    }

    private func playbackRange() -> ClosedRange<Int>? {
        guard let session = app.player.session, session.torrentID == row.id,
              let file = model.files.first(where: { $0.index == session.fileIndex }) else { return nil }
        return file.firstPiece...file.lastPiece
    }
}

/// Canvas-drawn dot-matrix piece map; scales to 100k+ pieces by binning several pieces per dot.
/// Have = indigo, arriving = pink with a glow, missing = dim, rare = dim amber, unavailable = dim red.
struct PieceMapView: View {
    static let cell: CGFloat = 8
    static let maxHeight: CGFloat = 400

    /// Height needed to draw `count` pieces at full cell size, capped (larger maps bin pieces).
    static func height(for count: Int, width: CGFloat) -> CGFloat {
        let columns = max(1, Int(width / cell))
        let rows = CGFloat((count + columns - 1) / columns)
        return min(maxHeight, max(cell, rows * cell))
    }

    let map: PieceMap
    var highlight: ClosedRange<Int>?
    @Environment(\.colorSchemeContrast) private var contrast

    private enum Kind { case have, partial, arriving, missing, rare, unavailable, unwanted }

    var body: some View {
        Canvas { context, size in
            let count = max(1, map.count)
            let cell = Self.cell
            let dot: CGFloat = contrast == .increased ? 5.5 : 6
            let inset = (cell - dot) / 2
            let columns = max(1, Int(size.width / cell))
            let maxCells = columns * max(1, Int(size.height / cell))
            let perCell = max(1, Int(ceil(Double(count) / Double(maxCells))))
            let cells = Int(ceil(Double(map.count) / Double(perCell)))
            var paths: [Kind: Path] = [:]
            var outline = Path()
            for c in 0..<cells {
                let start = c * perCell
                let end = min(map.count, start + perCell)
                var have = 0, downloading = 0, unavailable = 0, wanted = 0, rare = 0
                for i in start..<end {
                    switch map.states[i] {
                    case PieceMap.State.have.rawValue: have += 1
                    case PieceMap.State.downloading.rawValue: downloading += 1
                    case PieceMap.State.unavailable.rawValue: unavailable += 1
                    default: if i < map.availability.count, map.availability[i] == 1 { rare += 1 }
                    }
                    if i >= map.wanted.count || map.wanted[i] { wanted += 1 }
                }
                let kind: Kind
                if have == end - start { kind = .have }
                else if downloading > 0 { kind = .arriving }
                else if wanted == 0 { kind = .unwanted }
                else if unavailable == end - start { kind = .unavailable }
                else if have > 0 { kind = .partial }
                else if rare > 0 { kind = .rare }
                else { kind = .missing }
                let rect = CGRect(x: CGFloat(c % columns) * cell + inset, y: CGFloat(c / columns) * cell + inset, width: dot, height: dot)
                paths[kind, default: Path()].addEllipse(in: rect)
                if let highlight, start <= highlight.upperBound, end - 1 >= highlight.lowerBound {
                    outline.addEllipse(in: rect.insetBy(dx: -1, dy: -1))
                }
            }
            if let arriving = paths[.arriving] {
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: 3))
                    layer.fill(arriving, with: .color(Pulse.downloading.opacity(0.8)))
                }
            }
            let missingOpacity = contrast == .increased ? 1.6 : 1
            let fills: [(Kind, Color)] = [
                (.unwanted, Pulse.line.opacity(0.6)),
                (.missing, Pulse.line2.opacity(missingOpacity)),
                (.rare, Pulse.amber.opacity(0.4)),
                (.unavailable, Pulse.red.opacity(0.45)),
                (.partial, Pulse.seeding.opacity(0.5)),
                (.have, Pulse.seeding),
                (.arriving, Pulse.downloading),
            ]
            for (kind, color) in fills { if let path = paths[kind] { context.fill(path, with: .color(color)) } }
            if !outline.isEmpty { context.stroke(outline, with: .color(Pulse.green), lineWidth: 1.2) }
        }
    }
}

struct PieceLegend: View {
    var showsPlayback = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { items }
            VStack(alignment: .leading, spacing: 5) { items }
        }
        .font(Pulse.font(11))
        .foregroundStyle(Pulse.text2)
    }

    @ViewBuilder private var items: some View {
        item(Pulse.seeding, String(localized: "Have"))
        item(Pulse.downloading, String(localized: "Arriving now"), glow: true)
        item(Pulse.line2, String(localized: "Missing"))
        item(Pulse.amber.opacity(0.4), String(localized: "Only 1 peer has it"))
        item(Pulse.red.opacity(0.45), String(localized: "No peer has it"))
        item(Pulse.line.opacity(0.6), String(localized: "Skipped"))
        if showsPlayback { item(.clear, String(localized: "Preview file"), outline: Pulse.green) }
    }

    private func item(_ color: Color, _ text: String, glow: Bool = false, outline: Color? = nil) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
                .overlay(Circle().strokeBorder(outline ?? .clear, lineWidth: 1.2))
                .shadow(color: glow ? color.opacity(0.7) : .clear, radius: 3)
                .accessibilityHidden(true)
            Text(text).lineLimit(1).fixedSize()
        }
    }
}
