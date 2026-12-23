import SwiftUI
import TorrentiaDomain

struct RSSManagerView: View {
    @Environment(AppModel.self) private var app
    @State private var selection: Selection?
    @State private var addingFeed = false
    @State private var dryRunResults: [(rule: AutomationRule, item: FeedItem)]?

    enum Selection: Hashable { case feed(UUID), rule(UUID), failures }

    var body: some View {
        let rss = app.rss!
        WindowFrame {
            sidebar
        } content: {
            VStack(spacing: 0) {
                TopBar {
                    BarTitle(title: String(localized: "RSS Feeds"), subtitle: barSubtitle)
                    Spacer(minLength: 4)
                    BarGroup {
                        BarIconButton(title: String(localized: "Refresh All"), symbol: "arrow.clockwise") {
                            Task { await rss.refreshAll() }
                        }
                        BarIconButton(title: String(localized: "Dry Run"), symbol: "eye") {
                            Task { dryRunResults = await rss.runRules(dryRun: true) }
                        }
                        .accessibilityHint(Text("Shows what the enabled rules would add right now, without adding anything"))
                        .accessibilityIdentifier("rss.dryRun")
                        BarIconButton(title: String(localized: "Add Rule"), symbol: "wand.and.stars") {
                            let rule = AutomationRule(name: String(localized: "New Rule"))
                            rss.saveRule(rule)
                            selection = .rule(rule.id)
                        }
                        .accessibilityIdentifier("rss.addRule")
                    }
                    Button { addingFeed = true } label: {
                        BarProminentLabel(title: String(localized: "Add Feed"), symbol: "plus")
                    }
                    .buttonStyle(.pulsePrimary)
                    .accessibilityIdentifier("rss.addFeed")
                }
                Rectangle().fill(Pulse.line).frame(height: 1)
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .onAppear {
            if selection == nil {
                if QAAutomation.rssShowRule, let rule = rss.rules.first { selection = .rule(rule.id) }
                else if let feed = rss.feeds.first { selection = .feed(feed.id) }
            }
        }
        .pulseSheet(isPresented: $addingFeed) { AddFeedSheet { selection = .feed($0) } }
        .pulseSheet(isPresented: Binding(get: { dryRunResults != nil }, set: { if !$0 { dryRunResults = nil } })) {
            DryRunSheet(results: dryRunResults ?? [])
        }
        .frame(minWidth: 900, minHeight: 540)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rssManager")
    }

    private var barSubtitle: String {
        let rss = app.rss!
        let feeds = rss.feeds.count, rules = rss.rules.filter(\.isEnabled).count
        return String(localized: "\(feeds) feed(s) · \(rules) rule(s) on")
    }

    // MARK: Sidebar

    private var sidebar: some View {
        let rss = app.rss!
        return ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                sectionLabel(String(localized: "Feeds"))
                if rss.feeds.isEmpty {
                    Text(String(localized: "No feeds yet")).font(Pulse.caption).foregroundStyle(Pulse.text3)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                }
                ForEach(rss.feeds) { feed in
                    let refreshing = rss.refreshing.contains(feed.id)
                    PulseSidebarRow(title: feed.name,
                                    symbol: feed.lastError == nil ? "dot.radiowaves.up.forward" : "exclamationmark.triangle",
                                    count: refreshing ? nil : (rss.items[feed.id]?.count ?? 0),
                                    tint: feed.lastError == nil ? nil : Pulse.amber,
                                    selected: selection == .feed(feed.id)) { selection = .feed(feed.id) }
                        .opacity(feed.isEnabled ? 1 : 0.55)
                        .overlay(alignment: .trailing) {
                            if refreshing {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Pulse.green)
                                    .symbolEffect(.rotate, isActive: true)
                                    .padding(.trailing, 10)
                                    .allowsHitTesting(false)
                                    .accessibilityLabel(Text("Refreshing"))
                            }
                        }
                        .accessibilityValue(feed.isEnabled ? Text("") : Text("Disabled"))
                        .pulseContextMenu {
                            [
                                PulseMenuItem(title: String(localized: "Refresh"), symbol: "arrow.clockwise") { Task { await rss.refresh(feed.id) } },
                                PulseMenuItem(title: feed.isEnabled ? String(localized: "Disable") : String(localized: "Enable"),
                                              symbol: feed.isEnabled ? "pause.circle" : "play.circle") {
                                    var f = feed; f.isEnabled.toggle(); rss.updateFeed(f)
                                },
                                .divider,
                                PulseMenuItem(title: String(localized: "Remove Feed"), symbol: "trash", role: .destructive) { rss.removeFeed(feed.id) },
                            ]
                        }
                }

                sectionLabel(String(localized: "Download Rules")).padding(.top, 14)
                if rss.rules.isEmpty {
                    Text(String(localized: "No rules yet")).font(Pulse.caption).foregroundStyle(Pulse.text3)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                }
                ForEach(Array(rss.rules.enumerated()), id: \.element.id) { index, rule in
                    PulseSidebarRow(title: rule.name.isEmpty ? String(localized: "Untitled rule") : rule.name,
                                    symbol: rule.isEnabled ? "checkmark.circle.fill" : "circle",
                                    tint: rule.isEnabled ? Pulse.green : nil,
                                    selected: selection == .rule(rule.id)) { selection = .rule(rule.id) }
                        .opacity(rule.isEnabled ? 1 : 0.6)
                        .accessibilityValue(rule.isEnabled ? Text("On") : Text("Off"))
                        .pulseContextMenu {
                            [
                                PulseMenuItem(title: String(localized: "Move Up"), symbol: "arrow.up", isEnabled: index > 0) {
                                    rss.moveRules(from: IndexSet(integer: index), to: index - 1)
                                },
                                PulseMenuItem(title: String(localized: "Move Down"), symbol: "arrow.down", isEnabled: index < rss.rules.count - 1) {
                                    rss.moveRules(from: IndexSet(integer: index), to: index + 2)
                                },
                                .divider,
                                PulseMenuItem(title: String(localized: "Delete Rule"), symbol: "trash", role: .destructive) { rss.deleteRule(rule.id) },
                            ]
                        }
                }

                Rectangle().fill(Pulse.line).frame(height: 1).padding(.vertical, 10).padding(.horizontal, 6)
                PulseSidebarRow(title: String(localized: "Failures"), symbol: "exclamationmark.bubble",
                                count: rss.failures.count, tint: rss.failures.isEmpty ? nil : Pulse.red,
                                selected: selection == .failures) { selection = .failures }
            }
            .padding(.horizontal, 10)
            .padding(.top, WindowMetrics.trafficLightsInset)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.never)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title).pulseLabelStyle()
            .padding(.horizontal, 10).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        let rss = app.rss!
        switch selection {
        case .feed(let id): FeedItemsView(feedID: id)
        case .rule(let id):
            if let rule = rss.rules.first(where: { $0.id == id }) { RuleEditorView(rule: rule).id(id) }
        case .failures: FailuresView()
        case nil:
            PulseEmptyState(title: String(localized: "RSS Feeds"),
                            message: String(localized: "Add HTTPS feeds, then create rules that add matching torrents automatically. Preview matches before enabling a rule."),
                            symbol: "dot.radiowaves.up.forward") {
                Button(String(localized: "Add Feed…")) { addingFeed = true }
                    .buttonStyle(.pulsePrimary)
            }
        }
    }
}

// MARK: - Shared pieces

/// A Pulse text field whose identifier sits on the editable field itself (UI tests type into it).
private struct RSSField: View {
    let prompt: String
    @Binding var text: String
    var monospaced = false
    var identifier: String? = nil
    var onSubmit: (() -> Void)? = nil
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .font(monospaced ? Pulse.mono(12) : Pulse.body)
            .foregroundStyle(Pulse.text)
            .focused($focused)
            .onSubmit { onSubmit?() }
            .accessibilityIdentifier(identifier ?? "")
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous)
                    .strokeBorder(focused ? Pulse.green : (hovered ? Pulse.line2.opacity(1.8) : Pulse.fieldLine), lineWidth: focused ? 1.5 : 1)
            }
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: focused)
    }
}

/// A hairline that runs edge to edge between rows.
private struct RowHairline: View {
    var body: some View { Rectangle().fill(Pulse.line).frame(height: 1) }
}

/// A screen header inside the card: title, a mono subtitle and trailing actions.
private struct PaneTitle<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Pulse.title).foregroundStyle(Pulse.text).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(Pulse.mono(11)).foregroundStyle(Pulse.text3).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

// MARK: - Add feed

struct AddFeedSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.pulseDismiss) private var dismiss
    let onAdded: (UUID) -> Void
    @State private var url = ""
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        PulseModalCard(width: 460) {
            VStack(alignment: .leading, spacing: 16) {
                PulseModalHeader(title: String(localized: "Add Feed"),
                                 subtitle: String(localized: "Torrentia checks the feed for new items and runs your rules on them."))
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "Feed URL")).pulseLabelStyle()
                    RSSField(prompt: String(localized: "https://…"), text: $url, monospaced: true, identifier: "rss.feedURL") { add() }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "Name (optional)")).pulseLabelStyle()
                    RSSField(prompt: String(localized: "Uses the feed’s own title"), text: $name) { add() }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(Pulse.small).foregroundStyle(Pulse.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                PulseModalFooter {
                    Button(String(localized: "Cancel")) { dismiss() }
                    Button(String(localized: "Add Feed")) { add() }
                        .buttonStyle(.pulsePrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(url.isEmpty)
                        .accessibilityIdentifier("rss.feedAdd")
                }
            }
        }
    }

    private func add() {
        guard !url.isEmpty else { return }
        guard let u = URL(string: url.trimmingCharacters(in: .whitespaces)) else { error = String(localized: "That isn’t a valid URL."); return }
        do {
            let feed = try app.rss.addFeed(url: u, name: name)
            onAdded(feed.id)
            dismiss()
        } catch let e { error = e.localizedDescription }
    }
}

// MARK: - Feed items

struct FeedItemsView: View {
    @Environment(AppModel.self) private var app
    let feedID: UUID
    @State private var added = Set<String>()

    var body: some View {
        let rss = app.rss!
        let feed = rss.feeds.first { $0.id == feedID }
        let items = (rss.items[feedID] ?? []).sorted { ($0.publishedDate ?? .distantPast) > ($1.publishedDate ?? .distantPast) }
        VStack(alignment: .leading, spacing: 0) {
            if let feed {
                PaneTitle(title: feed.name, subtitle: Redactor().redact(url: feed.url)) {
                    if let last = feed.lastRefreshed {
                        Text(String(localized: "Updated \(TransferFormat.relative(last))")).font(Pulse.caption).foregroundStyle(Pulse.text3)
                    }
                    Button(String(localized: "Refresh")) { Task { await rss.refresh(feedID) } }
                        .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                        .disabled(rss.refreshing.contains(feedID))
                }
                if let error = feed.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(Pulse.small).foregroundStyle(Pulse.amber)
                        .padding(.horizontal, 20).padding(.bottom, 10)
                }
                RowHairline()
            }
            if items.isEmpty {
                PulseEmptyState(title: String(localized: "No items"),
                                message: String(localized: "Items appear after the feed refreshes."),
                                symbol: "tray") { EmptyView() }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            FeedItemRow(item: item, feedName: feed?.name, isAdded: isAdded(item)) { download(item) }
                            RowHairline()
                        }
                    }
                }
            }
        }
    }

    private func isAdded(_ item: FeedItem) -> Bool {
        if added.contains(item.id) { return true }
        if case .magnet(let m)? = item.downloadTarget, let id = m.id { return app.store.rows[id] != nil }
        return false
    }

    private func download(_ item: FeedItem) {
        switch item.downloadTarget {
        case .magnet(let m)?: app.add.addMagnet(m, origin: .user)
        case .remoteTorrent(let u)?: app.add.fetch(u, origin: .user)
        default: return
        }
        added.insert(item.id)
    }
}

private struct FeedItemRow: View {
    let item: FeedItem
    let feedName: String?
    let isAdded: Bool
    let download: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(isAdded ? Pulse.green : Pulse.line2)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(Pulse.body).foregroundStyle(Pulse.text).lineLimit(2)
                HStack(spacing: 8) {
                    Image(systemName: item.magnetURI != nil ? "link" : (item.torrentURL != nil ? "doc" : "questionmark.circle"))
                        .font(.system(size: 9, weight: .semibold))
                        .accessibilityLabel(item.magnetURI != nil ? Text("Magnet link") : (item.torrentURL != nil ? Text("Torrent file") : Text("No download link")))
                    if let date = item.publishedDate { Text(date, style: .date) }
                    if let size = item.size { Text(TransferFormat.bytes(size)).font(Pulse.mono(10.5)) }
                    if let ep = EpisodeParser.parse(item.title)?.key { Text(ep.uppercased()).font(Pulse.mono(10.5)) }
                }
                .font(Pulse.caption).foregroundStyle(Pulse.text3)
            }
            Spacer(minLength: 8)
            if isAdded {
                PulseChip(text: String(localized: "Added"), tint: Pulse.green, symbol: "checkmark")
                    .accessibilityLabel(Text("Added"))
            } else {
                Button(String(localized: "Download"), action: download)
                    .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                    .disabled(item.downloadTarget == nil)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovered ? Pulse.hover : .clear)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rule editor

struct RuleEditorView: View {
    @Environment(AppModel.self) private var app
    @State var rule: AutomationRule
    @State private var mustContain = ""
    @State private var mustNotContain = ""
    @State private var qualities = ""
    @State private var destinationName: String?

    var body: some View {
        let rss = app.rss!
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(localized: "Rule")).pulseLabelStyle()
                        Text(rule.name.isEmpty ? String(localized: "Untitled rule") : rule.name)
                            .font(Pulse.title).foregroundStyle(Pulse.text).lineLimit(1)
                    }
                    .padding(.leading, 4)

                    PulseGroup {
                        PulseRow(title: String(localized: "Name")) {
                            RSSField(prompt: String(localized: "Rule name"), text: $rule.name).frame(width: 240)
                        }
                        Toggle(String(localized: "Enabled"), isOn: $rule.isEnabled)
                            .accessibilityIdentifier("rss.rule.enabled")
                    }

                    PulseGroup(title: String(localized: "Match")) {
                        PulseRow(title: String(localized: "Pattern type")) {
                            PulsePicker(title: String(localized: "Pattern type"), selection: $rule.matchKind,
                                        options: AutomationRule.MatchKind.allCases.map { ($0, $0.title) }, width: 240)
                        }
                        PulseRow(title: String(localized: "Title pattern")) {
                            RSSField(prompt: "Show Name*", text: $rule.pattern, monospaced: true, identifier: "rss.rule.pattern")
                                .frame(width: 240)
                        }
                        Toggle(String(localized: "Case sensitive"), isOn: $rule.caseSensitive)
                        textRow(String(localized: "Must contain"), prompt: String(localized: "word, word"), text: $mustContain)
                        textRow(String(localized: "Must not contain"), prompt: String(localized: "word, word"), text: $mustNotContain)
                        textRow(String(localized: "Episodes"), prompt: "1x01-1x10; 2x-", text: $rule.episodeFilterText)
                        textRow(String(localized: "Qualities"), prompt: "1080p, 720p", text: $qualities)
                        Toggle(String(localized: "Skip episodes already downloaded"), isOn: $rule.suppressDuplicateEpisodes)
                        PulseRow(title: String(localized: "Only items newer than"),
                                 hint: String(localized: "Skips older items, for example when you add a feed with a long history.")) {
                            HStack(spacing: 10) {
                                if let days = rule.maximumAgeDays {
                                    PulseStepper(title: String(localized: "Days"), value: Binding(get: { days }, set: { rule.maximumAgeDays = $0 }),
                                                 range: 1...365, format: { String(localized: "\($0) d") })
                                }
                                Button { rule.maximumAgeDays = rule.maximumAgeDays == nil ? 30 : nil } label: {
                                    PulseSwitchTrack(isOn: rule.maximumAgeDays != nil)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text("Only items newer than"))
                                .accessibilityValue(rule.maximumAgeDays == nil ? Text("Off") : Text("On"))
                                .accessibilityAddTraits(.isToggle)
                                .accessibilityIdentifier("rss.rule.maxAge")
                            }
                        }
                        PulseRow(title: String(localized: "Size (MB)"), hint: String(localized: "Leave empty for no limit.")) {
                            HStack(spacing: 6) {
                                sizeField(String(localized: "Min"), bytes: $rule.minimumSize)
                                Text(verbatim: "–").foregroundStyle(Pulse.text3)
                                sizeField(String(localized: "Max"), bytes: $rule.maximumSize)
                            }
                        }
                    }

                    PulseGroup(title: String(localized: "Feeds")) {
                        if rss.feeds.isEmpty {
                            Text(String(localized: "Add a feed first.")).font(Pulse.small).foregroundStyle(Pulse.text3)
                        }
                        ForEach(rss.feeds) { feed in
                            Toggle(feed.name, isOn: Binding(get: { rule.feedIDs.isEmpty || rule.feedIDs.contains(feed.id) }, set: { on in
                                if rule.feedIDs.isEmpty { rule.feedIDs = Set(rss.feeds.map(\.id)) }
                                if on { rule.feedIDs.insert(feed.id) } else { rule.feedIDs.remove(feed.id) }
                                if rule.feedIDs.count == rss.feeds.count { rule.feedIDs = [] }
                            }))
                        }
                    }

                    PulseGroup(title: String(localized: "When matched")) {
                        PulseRow(title: String(localized: "Save to")) {
                            HStack(spacing: 8) {
                                Text(destinationName ?? String(localized: "Default folder"))
                                    .font(Pulse.mono(11.5)).foregroundStyle(Pulse.text2).lineLimit(1).truncationMode(.middle)
                                Button(String(localized: "Choose…")) { chooseFolder() }
                                    .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                            }
                        }
                        PulseRow(title: String(localized: "Label")) {
                            PulsePicker(title: String(localized: "Label"),
                                        selection: Binding(get: { rule.labelIDs.first }, set: { rule.labelIDs = $0.map { [$0] } ?? [] }),
                                        options: [(UUID?.none, String(localized: "None"))] + app.settings.labels.map { (UUID?.some($0.id), $0.name) },
                                        width: 200)
                        }
                        if !app.settings.groups.isEmpty {
                            PulseRow(title: String(localized: "Bandwidth group")) {
                                PulsePicker(title: String(localized: "Bandwidth group"), selection: $rule.groupID,
                                            options: [(UUID?.none, String(localized: "None"))] + app.settings.groups.map { (UUID?.some($0.id), $0.name) },
                                            width: 200)
                            }
                        }
                        PulseRow(title: String(localized: "Start")) {
                            PulsePicker(title: String(localized: "Start"), selection: $rule.startMode,
                                        options: AddTorrentOptions.StartMode.allCases.map { ($0, $0.title) }, width: 200)
                        }
                    }

                    if let error = rule.validationError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(Pulse.small).foregroundStyle(Pulse.amber)
                            .padding(.leading, 4)
                    }
                    HStack(spacing: 8) {
                        Button(String(localized: "Clear Download History")) { rss.clearHistory(ruleID: rule.id) }
                        Spacer()
                        Button(String(localized: "Save Rule")) { save() }
                            .buttonStyle(.pulsePrimary)
                            .keyboardShortcut("s")
                            .disabled(rule.validationError != nil)
                            .accessibilityIdentifier("rss.rule.save")
                    }
                }
                .padding(20)
            }
            .frame(minWidth: 380, maxWidth: .infinity)

            Rectangle().fill(Pulse.line).frame(width: 1)

            previewColumn
                .frame(width: 320)
        }
        .onAppear {
            mustContain = rule.mustContain.joined(separator: ", ")
            mustNotContain = rule.mustNotContain.joined(separator: ", ")
            qualities = rule.qualities.joined(separator: ", ")
            destinationName = rule.destinationBookmarkKey == nil ? nil : String(localized: "Chosen folder")
        }
    }

    private var previewColumn: some View {
        let preview = previewResults()
        let matched = preview.filter { $0.evaluation.matched }.count
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Preview")).pulseLabelStyle()
                Text(String(localized: "\(matched) of \(preview.count) current items would be added."))
                    .font(Pulse.small).foregroundStyle(Pulse.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("rss.rule.previewSummary")
            }
            .padding(16)
            RowHairline()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(preview, id: \.item.id) { entry in
                        PreviewRow(title: entry.item.title, evaluation: entry.evaluation)
                        RowHairline()
                    }
                }
            }
        }
    }

    private func textRow(_ title: String, prompt: String, text: Binding<String>) -> some View {
        PulseRow(title: title) {
            RSSField(prompt: prompt, text: text, monospaced: true).frame(width: 240)
        }
    }

    private func sizeField(_ prompt: String, bytes: Binding<Int64?>) -> some View {
        PulseFieldBox {
            TextField(prompt, value: Binding(get: { bytes.wrappedValue.map { Int($0 / 1_000_000) } },
                                             set: { bytes.wrappedValue = $0.map { Int64($0) * 1_000_000 } }), format: .number)
                .font(Pulse.mono(12))
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(Text(prompt))
        }
        .frame(width: 84)
    }

    private func chooseFolder() {
        guard let url = OpenPanels.chooseFolder(message: String(localized: "Where should this rule save downloads?")) else { return }
        Task {
            if let record = try? await app.bookmarks.remember(url, role: .downloadFolder, key: "rule-\(rule.id.uuidString)") {
                rule.destinationBookmarkKey = record.id
                destinationName = url.lastPathComponent
            }
        }
    }

    private func split(_ s: String) -> [String] {
        s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var draft: AutomationRule {
        var r = rule
        r.mustContain = split(mustContain)
        r.mustNotContain = split(mustNotContain)
        r.qualities = split(qualities)
        return r
    }

    private func previewResults() -> [(item: FeedItem, evaluation: RuleEvaluation)] {
        app.rss.preview(draft)
    }

    private func save() {
        rule = draft
        app.rss.saveRule(rule)
    }
}

private struct PreviewRow: View {
    let title: String
    let evaluation: RuleEvaluation
    @State private var hovered = false

    var body: some View {
        let symbol = evaluation.matched ? "checkmark.circle.fill" : (evaluation.isDuplicate ? "equal.circle" : "xmark.circle")
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(evaluation.matched ? Pulse.green : Pulse.text3)
                .accessibilityLabel(evaluation.matched ? Text("Matches") : (evaluation.isDuplicate ? Text("Already downloaded") : Text("No match")))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Pulse.small).foregroundStyle(evaluation.matched ? Pulse.text : Pulse.text2).lineLimit(2)
                if let reason = evaluation.reasons.last, !reason.isEmpty {
                    Text(reason).font(Pulse.caption).foregroundStyle(Pulse.text3).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovered ? Pulse.hover : .clear)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Dry run

struct DryRunSheet: View {
    @Environment(\.pulseDismiss) private var dismiss
    let results: [(rule: AutomationRule, item: FeedItem)]

    var body: some View {
        PulseModalCard(width: 560) {
            VStack(alignment: .leading, spacing: 16) {
                PulseModalHeader(title: String(localized: "Dry Run"),
                                 subtitle: results.isEmpty ? String(localized: "No enabled rule matches any current item. Nothing would be added.")
                                 : String(localized: "These \(results.count) item(s) would be added now. Nothing has been added."))
                if !results.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.offset) { index, r in
                            if index > 0 { RowHairline() }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.item.title).font(Pulse.body).foregroundStyle(Pulse.text).lineLimit(2)
                                Text(String(localized: "Rule: \(r.rule.name)")).font(Pulse.caption).foregroundStyle(Pulse.text3)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .frame(height: 240)
                .background(Pulse.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Pulse.line, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                PulseModalFooter(hint: String(localized: "esc · return")) {
                    Button(String(localized: "Done")) { dismiss() }
                        .buttonStyle(.pulsePrimary)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .accessibilityIdentifier("rss.dryRunSheet")
    }
}

// MARK: - Failures

struct FailuresView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let rss = app.rss!
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle(title: String(localized: "Refresh Failures"),
                      subtitle: rss.failures.isEmpty ? nil : String(localized: "\(rss.failures.count) failure(s)")) {
                Button(String(localized: "Clear")) { rss.clearFailures(nil) }
                    .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                    .disabled(rss.failures.isEmpty)
            }
            RowHairline()
            if rss.failures.isEmpty {
                PulseEmptyState(title: String(localized: "No failures"),
                                message: String(localized: "Every feed refreshed without errors."),
                                symbol: "checkmark.circle") { EmptyView() }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rss.failures) { failure in
                            FailureRow(feedName: rss.feeds.first { $0.id == failure.feedID }?.name ?? String(localized: "Removed feed"),
                                       message: failure.message, date: failure.date)
                            RowHairline()
                        }
                    }
                }
            }
        }
    }
}

private struct FailureRow: View {
    let feedName: String
    let message: String
    let date: Date
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11)).foregroundStyle(Pulse.red)
                .padding(.top, 2)
                .accessibilityLabel(Text("Failed"))
            VStack(alignment: .leading, spacing: 3) {
                Text(feedName).font(Pulse.font(13, .medium)).foregroundStyle(Pulse.text)
                Text(message).font(Pulse.small).foregroundStyle(Pulse.text2).fixedSize(horizontal: false, vertical: true)
                Text(date, format: .dateTime).font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovered ? Pulse.hover : .clear)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
    }
}
