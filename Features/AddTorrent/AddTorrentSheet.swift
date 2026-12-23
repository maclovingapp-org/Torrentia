import SwiftUI
import TorrentiaDomain

/// Review sheet shown before a torrent is added: metadata, files and priorities, security
/// findings, destination with free space, and start options.
struct AddTorrentSheet: View {
    @Bindable var draft: AddTorrentDraft

    var body: some View {
        // The modal host reuses the view when the next draft replaces this one, so give each
        // draft its own identity (and its own file tree state).
        AddTorrentContent(draft: draft).id(draft.id)
    }
}

private struct AddTorrentContent: View {
    @Environment(AppModel.self) private var app
    @Bindable var draft: AddTorrentDraft
    @State private var tree: FileTreeModel?
    @State private var sortKey: FileSortKey = .name
    @State private var ascending = true
    @State private var optionsOpen = false
    @State private var choosingFolder = false
    @State private var inOrder: Bool

    init(draft: AddTorrentDraft) {
        self.draft = draft
        _inOrder = State(initialValue: draft.startMode == .sequential)
    }

    var body: some View {
        PulseModalCard(width: 840) {
            HStack(alignment: .top, spacing: 24) {
                summaryColumn
                    .frame(width: 250)
                VStack(alignment: .leading, spacing: 14) {
                    PulseModalHeader(title: String(localized: "Add torrent"),
                                     subtitle: String(localized: "Choose what to download and where it goes."))
                    filesBox
                    destinationSection
                    optionsSection
                    footer
                }
                .frame(maxWidth: .infinity)
            }
        }
        .onAppear {
            if tree == nil, let meta = draft.metadata {
                tree = FileTreeModel(entries: meta.files.filter { !$0.attributes.contains(.padFile) }
                    .map { .init(index: $0.index, path: $0.path, size: $0.size) })
            }
        }
        .onChange(of: inOrder) { _, ordered in
            if draft.startMode != .paused { draft.startMode = ordered ? .sequential : .start }
        }
        .onDisappear {
            // Esc closes the modal without going through Cancel: drop the draft so it doesn't
            // linger in the queue. If another modal replaced this one, keep it queued: it comes
            // back when that modal closes.
            if app.add.draft(draft.id) != nil, app.presentedSheet == nil { app.add.cancel(draft) }
        }
        .accessibilityIdentifier("addTorrentSheet")
    }

    // MARK: Summary (left)

    private var summaryColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            torrentCard
            Text(draft.name)
                .font(Pulse.font(13.5))
                .foregroundStyle(Pulse.text)
                .lineLimit(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let report = draft.report {
                SecurityReportView(report: report)
            } else if draft.metadata == nil {
                PulseChip(text: String(localized: "Security check runs when the files arrive"), symbol: "clock")
            }
            details
        }
    }

    private var torrentCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(draft.metadata == nil ? String(localized: "Magnet link") : String(localized: "New torrent"))
                    .font(Pulse.font(13))
                Spacer()
                Image(systemName: draft.metadata == nil ? "link" : "doc").font(.system(size: 12)).opacity(0.85)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 8) {
                if let meta = draft.metadata {
                    LCDText(text: TransferFormat.bytes(meta.totalSize), size: 46, color: .white)
                    Text(cardCaption(meta))
                        .font(Pulse.font(11.5, .light)).foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2)
                } else {
                    LCDText(text: "--", size: 46, color: .white.opacity(0.6))
                    Text(String(localized: "Waiting for peers to send the file list"))
                        .font(Pulse.font(11.5, .light)).foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(height: 200)
        .background(StateCardBackground(tint: Pulse.metadata))
        .accessibilityElement(children: .combine)
    }

    private func cardCaption(_ meta: TorrentMetadata) -> String {
        let count = meta.visibleFiles.count
        let files = count == 1 ? String(localized: "1 file") : String(localized: "\(count) files")
        return String(localized: "\(files) · \(meta.numPieces) pieces of \(TransferFormat.pieceSize(meta.pieceLength))")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(detailLines, id: \.self) { line in
                Text(line).font(Pulse.caption).foregroundStyle(Pulse.text3).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
    }

    private var detailLines: [String] {
        var lines: [String] = []
        if let meta = draft.metadata {
            var kind = meta.protocolVersion.displayName
            if meta.isPrivate { kind += " · " + String(localized: "Private") }
            lines.append(kind)
            if let host = meta.trackers.first.flatMap({ URL(string: $0.url)?.host() }) {
                lines.append(meta.trackers.count == 1 ? String(localized: "Tracker: \(host)")
                             : String(localized: "Trackers: \(host) and \(meta.trackers.count - 1) more"))
            } else {
                lines.append(String(localized: "No trackers"))
            }
            if let creator = meta.creator { lines.append(String(localized: "Created by \(creator)")) }
            if let comment = meta.comment { lines.append(comment) }
        } else {
            lines.append(draft.infoHashes.protocolVersion.displayName)
        }
        lines.append(draft.sourceDescription)
        return lines
    }

    // MARK: Files

    @ViewBuilder
    private var filesBox: some View {
        if let tree, draft.metadata != nil {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    PulseTextField(prompt: String(localized: "Filter files"),
                                   text: Binding(get: { tree.search }, set: { tree.search = $0 }),
                                   icon: "magnifyingglass", clearOnEscape: true)
                        .accessibilityIdentifier("add.fileSearch")
                    Button { optionsOpen.toggle() } label: { Image(systemName: "checklist") }
                        .buttonStyle(PulseIconButtonStyle(size: 30))
                        .pulseMenu(isPresented: $optionsOpen) { selectionMenu(tree) }
                        .pulseHelp(String(localized: "Select or expand files"))
                        .accessibilityLabel(Text("File selection options"))
                }
                .padding(10)
                Rectangle().fill(Pulse.line).frame(height: 1)
                HStack(spacing: 8) {
                    Color.clear.frame(width: 60)
                    sortHeader(String(localized: "Name"), .name)
                    Spacer(minLength: 8)
                    sortHeader(String(localized: "Size"), .size).frame(width: 74, alignment: .trailing)
                    sortHeader(String(localized: "Priority"), .priority).frame(width: 96, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .frame(height: 28)
                let nodes = sorted(tree.visible)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(nodes) { node in
                            FileTreeRow(node: node, isExpanded: tree.expanded.contains(node.id), selection: selectionState(node),
                                        showsDisclosure: tree.search.isEmpty,
                                        onToggleExpand: { tree.toggle(node) },
                                        onToggleSelection: { setWanted(node, $0) }) {
                                Text(TransferFormat.bytes(node.size))
                                    .font(Pulse.mono(11))
                                    .foregroundStyle(Pulse.text2)
                                    .lineLimit(1)
                                    .frame(width: 74, alignment: .trailing)
                                FilePriorityChip(priority: commonPriority(node)) { p in
                                    for i in node.fileIndexes { draft.priorities[i] = p }
                                }
                                .frame(width: 96, alignment: .leading)
                            }
                        }
                        if nodes.isEmpty {
                            Text(String(localized: "No files match “\(tree.search)”."))
                                .font(Pulse.small).foregroundStyle(Pulse.text3)
                                .padding(20)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(minHeight: 96, idealHeight: 210, maxHeight: 220)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("add.fileList")
            }
            .pulseCard(radius: 12)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PulseDotProgress(value: 0.3, tint: Pulse.metadata, count: 8, dot: 4).frame(width: 60)
                    Text(String(localized: "Files appear once peers send the torrent’s metadata."))
                        .font(Pulse.body).foregroundStyle(Pulse.text)
                }
                Text(String(localized: "You can choose files later in the Files pane. Torrentia checks them for risky content when they arrive."))
                    .font(Pulse.small).foregroundStyle(Pulse.text2)
                    .fixedSize(horizontal: false, vertical: true)
                if case .magnet(let magnet) = draft.source {
                    InfoGrid {
                        if let v1 = magnet.infoHashes.v1 { InfoRow(String(localized: "Info hash"), v1, monospaced: true, selectable: true) }
                        if let v2 = magnet.infoHashes.v2 { InfoRow(String(localized: "v2 hash"), v2, monospaced: true, selectable: true) }
                        InfoRow(String(localized: "Trackers"), "\(magnet.trackers.count)")
                    }
                    .padding(.top, 4)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pulseCard(radius: 12)
        }
    }

    private func sortHeader(_ title: String, _ key: FileSortKey) -> some View {
        SortHeaderButton(title: title, active: sortKey == key, ascending: ascending) {
            if sortKey == key { ascending.toggle() } else {
                sortKey = key
                // Names read A to Z first; sizes and priorities biggest first.
                ascending = key == .name
            }
        }
    }

    private func selectionMenu(_ tree: FileTreeModel) -> [PulseMenuItem] {
        var items = [
            PulseMenuItem(title: String(localized: "Select All"), symbol: "checkmark.square") { draft.setAll(.normal) },
            PulseMenuItem(title: String(localized: "Select None"), symbol: "square") { draft.setAll(.skip) },
        ]
        if tree.hasFolders {
            items.append(.divider)
            items.append(PulseMenuItem(title: String(localized: "Expand All"), symbol: "chevron.down") { tree.expandAll() })
            items.append(PulseMenuItem(title: String(localized: "Collapse All"), symbol: "chevron.right") { tree.collapseAll() })
        }
        return items
    }

    /// Orders siblings by the chosen column, keeping each folder's contents under it.
    private func sorted(_ nodes: [FileTreeNode]) -> [FileTreeNode] {
        if sortKey == .name && ascending { return nodes }  // the tree is built in this order
        let ids = Set(nodes.map(\.id))
        var children: [String: [FileTreeNode]] = [:]
        for node in nodes {
            let parent = node.parentID.flatMap { ids.contains($0) ? $0 : nil } ?? ""
            children[parent, default: []].append(node)
        }
        var result: [FileTreeNode] = []
        result.reserveCapacity(nodes.count)
        func emit(_ key: String) {
            for node in (children[key] ?? []).sorted(by: less) {
                result.append(node)
                emit(node.id)
            }
        }
        emit("")
        return result
    }

    private func less(_ a: FileTreeNode, _ b: FileTreeNode) -> Bool {
        let byName = a.name.localizedStandardCompare(b.name)
        switch sortKey {
        case .name:
            if a.isFolder != b.isFolder { return a.isFolder }
            return ascending ? byName == .orderedAscending : byName == .orderedDescending
        case .size:
            if a.size != b.size { return ascending ? a.size < b.size : a.size > b.size }
        case .priority:
            let pa = rank(a), pb = rank(b)
            if pa != pb { return ascending ? pa < pb : pa > pb }
        }
        return byName == .orderedAscending
    }

    private func rank(_ node: FileTreeNode) -> Int {
        node.fileIndexes.map { draft.priorities[$0].rawValue }.max() ?? 0
    }

    /// The files' shared priority, or nil when a folder's files differ.
    private func commonPriority(_ node: FileTreeNode) -> FilePriority? {
        let values = Set(node.fileIndexes.map { draft.priorities[$0] })
        return values.count == 1 ? values.first : nil
    }

    private func selectionState(_ node: FileTreeNode) -> SelectionState {
        let wanted = node.fileIndexes.filter { draft.priorities[$0].isWanted }.count
        if wanted == 0 { return .off }
        return wanted == node.fileIndexes.count ? .on : .mixed
    }

    private func setWanted(_ node: FileTreeNode, _ on: Bool) {
        for index in node.fileIndexes { draft.priorities[index] = on ? (draft.priorities[index].isWanted ? draft.priorities[index] : .normal) : .skip }
    }

    // MARK: Destination

    private var labelKey: String? { draft.labelIDs.first.flatMap { app.settings.labelDestinations[$0] } }
    private var labelName: String? { draft.labelIDs.first.flatMap { id in app.settings.labels.first { $0.id == id }?.name } }

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            FolderField(title: String(localized: "Save to"), path: FolderDisplay.short(draft.destination.path),
                        free: draft.freeBytes, highlighted: choosingFolder) {
                Button(String(localized: "Change…")) { choosingFolder.toggle() }
                    .buttonStyle(PulseButtonStyle(compact: true))
                    .pulsePopover(isPresented: $choosingFolder) {
                        FolderChoiceList(bookmarks: app.bookmarks, labelName: labelName, labelKey: labelKey,
                                         current: draft.destination.path,
                                         otherMessage: String(localized: "Choose where to save “\(draft.name)”")) { url in
                            choose(url)
                        }
                    }
                    .accessibilityIdentifier("add.changeDestination")
            }
            .pulseHelp(draft.destination.path)
            if let shortfall = draft.spaceShortfall {
                SheetStatusLine(text: String(localized: "Not enough space: \(TransferFormat.bytes(shortfall)) more is needed. Deselect some files or choose another disk."),
                                symbol: "exclamationmark.triangle.fill", tint: Pulse.amber)
                    .accessibilityIdentifier("add.spaceWarning")
            }
            if !draft.destinationWritable {
                SheetStatusLine(text: String(localized: "Torrentia can’t write here. Choose the folder again to grant access."),
                                symbol: "lock.fill", tint: Pulse.red)
            }
            if !draft.existingPaths.isEmpty {
                SheetStatusLine(text: String(localized: "\(draft.existingPaths.count) file(s) already exist here. Torrentia checks them instead of overwriting."),
                                symbol: "doc.on.doc", tint: Pulse.text3)
            }
        }
    }

    private func choose(_ url: URL) {
        Task {
            _ = try? await app.bookmarks.remember(url, role: .downloadFolder)
            draft.destination = url
            draft.refreshDestinationFacts()
        }
    }

    private func selectLabel(_ id: UUID?) {
        draft.labelIDs = id.map { [$0] } ?? []
        guard let id else { return }
        Task {
            if let url = await app.add.destination(forLabel: id) {
                draft.destination = url
                draft.refreshDestinationFacts()
            }
        }
    }

    // MARK: Options

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !app.settings.labels.isEmpty {
                HStack(spacing: 10) {
                    Text(String(localized: "Label")).font(Pulse.body)
                    Spacer(minLength: 8)
                    if let labelName { Text(labelName).font(Pulse.small).foregroundStyle(Pulse.text2).lineLimit(1) }
                    labelDots
                }
                if !draft.labelIDs.isEmpty {
                    Toggle(String(localized: "Remember this folder for the label"), isOn: $draft.rememberDestinationForLabel)
                        .toggleStyle(.pulseCheckbox)
                }
            }
            if !app.settings.groups.isEmpty {
                HStack {
                    Text(String(localized: "Bandwidth group")).font(Pulse.body)
                    Spacer(minLength: 8)
                    PulsePicker(title: String(localized: "Bandwidth group"), selection: $draft.groupID,
                                options: [(UUID?.none, String(localized: "None"))] + app.settings.groups.map { (UUID?.some($0.id), $0.name) },
                                width: 180)
                }
            }
            HStack {
                Text(String(localized: "Download order")).font(Pulse.body)
                    .foregroundStyle(startNow ? Pulse.text : Pulse.text3)
                Spacer(minLength: 8)
                PulseSegmented(selection: $inOrder, options: [(false, String(localized: "Rarest first")), (true, String(localized: "In order"))],
                               compact: true)
                    .disabled(!startNow)
                    .opacity(startNow ? 1 : 0.45)
                    .pulseHelp(String(localized: "In order downloads from the start of each file, so you can preview it sooner."))
                    .accessibilityLabel(Text("Download order"))
            }
            Toggle(String(localized: "Start right away"), isOn: Binding(get: { startNow }, set: { on in
                draft.startMode = on ? (inOrder ? .sequential : .start) : .paused
            }))
            .toggleStyle(.pulseCheckbox)
            .accessibilityIdentifier("add.startMode")
        }
    }

    private var startNow: Bool { draft.startMode != .paused }

    @ViewBuilder
    private var labelDots: some View {
        let labels = app.settings.labels
        if labels.count > 8 {
            PulsePicker(title: String(localized: "Label"), selection: Binding(get: { draft.labelIDs.first }, set: { selectLabel($0) }),
                        options: [(UUID?.none, String(localized: "None"))] + labels.map { (UUID?.some($0.id), $0.name) }, width: 170)
        } else {
            HStack(spacing: 8) {
                LabelDot(color: nil, name: String(localized: "No label"), selected: draft.labelIDs.isEmpty) { selectLabel(nil) }
                ForEach(labels) { label in
                    LabelDot(color: label.color.color, name: label.name, selected: draft.labelIDs.first == label.id) { selectLabel(label.id) }
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        PulseModalFooter(hint: String(localized: "esc cancel · return add")) {
            if let meta = draft.metadata {
                Text(String(localized: "\(draft.selectedFileCount) of \(meta.visibleFiles.count) files · \(TransferFormat.bytes(draft.selectedBytes))"))
                    .font(Pulse.mono(10.5)).foregroundStyle(Pulse.text2)
                    .lineLimit(1)
                    .accessibilityIdentifier("add.selectionSummary")
            }
            Button(String(localized: "Cancel")) { app.add.cancel(draft) }
                .accessibilityIdentifier("add.cancel")
            Button(String(localized: "Add torrent")) { app.add.commit(draft) }
                .buttonStyle(.pulsePrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.canAdd)
                .accessibilityIdentifier("add.confirm")
        }
    }
}

private enum FileSortKey { case name, size, priority }

/// A colour dot that picks a label; "No label" is an empty ring with a slash.
private struct LabelDot: View {
    let color: Color?
    let name: String
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if let color {
                    Circle().fill(color)
                } else {
                    Circle().strokeBorder(Pulse.text3, lineWidth: 1.5)
                    Rectangle().fill(Pulse.text3).frame(width: 1.5, height: 12).rotationEffect(.degrees(45))
                }
            }
            .frame(width: 16, height: 16)
            .overlay(Circle().strokeBorder(Pulse.text, lineWidth: selected ? 2 : (hovered ? 1 : 0)).padding(-4))
            .padding(4)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pulseHelp(name)
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Security Center findings for a torrent, as a chip that opens the list. Never labels content "safe".
struct SecurityReportView: View {
    let report: SecurityReport
    @State private var expanded: Bool
    @State private var findingsHeight: CGFloat = 120

    init(report: SecurityReport) {
        self.report = report
        // Warnings are shown open; informational notes stay tucked away.
        _expanded = State(initialValue: report.hasWarnings)
    }

    private var tint: Color {
        guard let top = report.highestSeverity else { return Pulse.green }
        return top == .info ? Pulse.text2 : top.tint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if report.findings.isEmpty {
                PulseChip(text: String(localized: "Security check: no risky files"), tint: Pulse.green, symbol: "checkmark")
                    .pulseHelp(SecurityReport.disclaimer)
            } else {
                let top = report.highestSeverity ?? .info
                Button { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } label: {
                    HStack(spacing: 5) {
                        Image(systemName: top.symbolName).font(.system(size: 9, weight: .semibold))
                        Text(report.findings.count == 1 ? String(localized: "Security check: 1 note") : String(localized: "Security check: \(report.findings.count) notes"))
                            .lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    .font(Pulse.font(11))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(tint.opacity(0.1), in: Capsule())
                    .overlay(Capsule().strokeBorder(tint.opacity(0.55), lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                if expanded {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(report.findings) { finding in
                                HStack(alignment: .firstTextBaseline, spacing: 7) {
                                    Image(systemName: finding.severity.symbolName).font(.system(size: 10))
                                        .foregroundStyle(finding.severity.tint)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(finding.severity.label): \(finding.title)").font(Pulse.font(12, .medium)).foregroundStyle(Pulse.text)
                                        Text(finding.detail).font(Pulse.caption).foregroundStyle(Pulse.text2).fixedSize(horizontal: false, vertical: true)
                                        if !finding.paths.isEmpty {
                                            Text(finding.paths.prefix(4).joined(separator: "\n") + (finding.affectedCount > 4 ? "\n" + String(localized: "…and \(finding.affectedCount - 4) more") : ""))
                                                .font(Pulse.mono(10))
                                                .foregroundStyle(Pulse.text3)
                                                .textSelection(.enabled)
                                        }
                                    }
                                }
                                .accessibilityElement(children: .combine)
                            }
                            Text(SecurityReport.disclaimer)
                                .font(Pulse.caption)
                                .foregroundStyle(Pulse.text3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { findingsHeight = $0 }
                    }
                    .frame(height: min(max(findingsHeight, 1), 200))
                    .scrollBounceBehavior(.basedOnSize)
                    .background(tint.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.25), lineWidth: 1))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("add.securityReport")
    }
}
