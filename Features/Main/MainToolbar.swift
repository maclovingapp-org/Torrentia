import SwiftUI
import TorrentiaDomain

/// The home screen's bar: quick filter tabs, more filters, search and Add. The tabs start right
/// after the window buttons, like the torrent view's bar.
struct MainTopBar: View {
    var searchFocus: FocusState<Bool>.Binding
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var showAdd = false
    @State private var showFilters = false
    @State private var editingLabel: TorrentLabel?
    @State private var editingFilter: SmartFilter?

    /// The filters with their own tab; everything else is in the Filters menu.
    static let tabs: [StatusFilter] = [.all, .downloading, .seeding, .errors]

    static let leadingInset: CGFloat = 84   // clear of the window buttons
    static let spacing: CGFloat = 12

    var body: some View {
        @Bindable var store = app.store
        HStack(spacing: Self.spacing) {
            filterTabs

            Button { showFilters.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease")
                    // With a label, group or smart filter on, the button names it.
                    Text(isCustomFilter ? Self.short(customFilterName) : String(localized: "Filters"))
                        .lineLimit(1)
                }
            }
            .buttonStyle(PulseButtonStyle(kind: isCustomFilter ? .primary : .secondary, compact: true))
            .pulseMenu(isPresented: $showFilters) { filterMenu }
            .pulseHelp(String(localized: "Statuses, labels, bandwidth groups and smart filters"))
            .accessibilityIdentifier("toolbar.filters")

            Spacer(minLength: 8)

            AlternativeSpeedToggle()

            SearchField(text: $store.searchText, focus: searchFocus)
                .frame(minWidth: 170, idealWidth: 240, maxWidth: 280)

            Button { showAdd.toggle() } label: {
                Label(String(localized: "Add"), systemImage: "plus").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.pulsePrimary)
            .pulseMenu(isPresented: $showAdd) {
                [PulseMenuItem(title: String(localized: "Open Torrent File…"), symbol: "doc.badge.plus", shortcut: "⌘O") { OpenPanels.chooseTorrents(app) },
                 PulseMenuItem(title: String(localized: "Add Magnet Link or URL…"), symbol: "link", shortcut: "⌘L") { app.presentedSheet = .addMagnet },
                 .divider,
                 PulseMenuItem(title: String(localized: "Create Torrent…"), symbol: "hammer") { openWindow(id: WindowID.creator) }]
            }
            .pulseHelp(String(localized: "Add a torrent file, magnet link or URL, or create a torrent"))
            .accessibilityIdentifier("toolbar.add")
        }
        .padding(.leading, Self.leadingInset)
        .padding(.trailing, 14)
        .frame(height: 56)
        .pulseSheet(item: $editingLabel) { label in
            LabelEditor(label: label) { saved in
                if let i = app.settings.labels.firstIndex(where: { $0.id == saved.id }) { app.settings.labels[i] = saved }
                else { app.settings.labels.append(saved) }
            }
        }
        .pulseSheet(item: $editingFilter) { filter in
            SmartFilterEditor(filter: filter) { saved in
                if let i = app.settings.smartFilters.firstIndex(where: { $0.id == saved.id }) { app.settings.smartFilters[i] = saved }
                else { app.settings.smartFilters.append(saved) }
                app.store.sidebar = .smart(saved.id)
            }
        }
    }

    private var filterTabs: some View {
        HStack(spacing: 2) {
            ForEach(Self.tabs) { filter in
                FilterTab(title: filter == .errors ? String(localized: "Issues") : filter.title,
                          count: app.store.statusCounts[filter] ?? 0,
                          selected: app.store.sidebar == .status(filter),
                          alert: filter == .errors && (app.store.statusCounts[.errors] ?? 0) > 0) {
                    app.store.sidebar = .status(filter)
                }
                .accessibilityIdentifier("sidebar.\(filter.rawValue)")
            }
        }
        .padding(3)
        .background(Pulse.field, in: Capsule())
        .overlay(Capsule().strokeBorder(Pulse.line, lineWidth: 1))
        .fixedSize()
    }

    private var isCustomFilter: Bool {
        if case .status(let f) = app.store.sidebar { return !Self.tabs.contains(f) }
        return true
    }

    private var filterMenu: [PulseMenuItem] {
        let store = app.store
        func status(_ f: StatusFilter) -> PulseMenuItem {
            PulseMenuItem(title: "\(f.title)  \(store.statusCounts[f] ?? 0)", symbol: f.symbolName, isChecked: store.sidebar == .status(f)) { store.sidebar = .status(f) }
        }
        var items: [PulseMenuItem] = [StatusFilter.completed, .active, .paused, .queued, .stalled, .checking, .recentlyAdded].map(status)
        var labels = app.settings.labels.map { label in
            PulseMenuItem(title: "\(label.name)  \(store.labelCounts[label.id] ?? 0)", symbol: label.symbolName,
                          isChecked: store.sidebar == .label(label.id)) { store.sidebar = .label(label.id) }
        }
        labels.append(.divider)
        labels.append(PulseMenuItem(title: String(localized: "New Label…"), symbol: "plus") {
            editingLabel = TorrentLabel(name: "", color: .blue, symbolName: "tag")
        })
        if let current = app.settings.labels.first(where: { store.sidebar == .label($0.id) }) {
            labels.append(PulseMenuItem(title: String(localized: "Edit “\(current.name)”…"), symbol: "pencil") { editingLabel = current })
            labels.append(PulseMenuItem(title: String(localized: "Delete “\(current.name)”"), symbol: "trash", role: .destructive) {
                app.settings.labels.removeAll { $0.id == current.id }
                store.sidebar = .status(.all)
            })
        }
        items.append(.divider)
        items.append(PulseMenuItem(title: String(localized: "Labels"), symbol: "tag", children: labels))
        if !app.settings.groups.isEmpty {
            items.append(PulseMenuItem(title: String(localized: "Bandwidth Groups"), symbol: "speedometer", children: app.settings.groups.map { group in
                PulseMenuItem(title: group.name, isChecked: store.sidebar == .group(group.id)) { store.sidebar = .group(group.id) }
            }))
        }
        var smart = app.settings.smartFilters.map { filter in
            PulseMenuItem(title: filter.name, symbol: filter.symbolName, isChecked: store.sidebar == .smart(filter.id)) { store.sidebar = .smart(filter.id) }
        }
        smart.append(.divider)
        smart.append(PulseMenuItem(title: String(localized: "New Smart Filter…"), symbol: "plus") {
            editingFilter = SmartFilter(name: "", conditions: [SmartCondition(field: .name, comparison: .contains, value: "")])
        })
        if let current = app.settings.smartFilters.first(where: { store.sidebar == .smart($0.id) }) {
            smart.append(PulseMenuItem(title: String(localized: "Edit “\(current.name)”…"), symbol: "pencil") { editingFilter = current })
            smart.append(PulseMenuItem(title: String(localized: "Delete “\(current.name)”"), symbol: "trash", role: .destructive) {
                app.settings.smartFilters.removeAll { $0.id == current.id }
                store.sidebar = .status(.all)
            })
        }
        items.append(PulseMenuItem(title: String(localized: "Smart Filters"), symbol: "line.3.horizontal.decrease.circle", children: smart))
        return items
    }

    /// A filter name short enough for the button; the full name is in the Filters menu.
    static func short(_ name: String) -> String {
        name.count > 22 ? String(name.prefix(21)).trimmingCharacters(in: .whitespaces) + "…" : name
    }

    private var customFilterName: String {
        switch app.store.sidebar {
        case .status(let f): f.title
        case .label(let id): app.settings.labels.first { $0.id == id }?.name ?? String(localized: "Label")
        case .group(let id): app.settings.groups.first { $0.id == id }?.name ?? String(localized: "Group")
        case .tracker(let host): host
        case .smart(let id): app.settings.smartFilters.first { $0.id == id }?.name ?? String(localized: "Smart Filter")
        }
    }
}

/// One quick filter: its name and count; the selected tab is a white capsule.
private struct FilterTab: View {
    let title: String
    let count: Int
    let selected: Bool
    var alert = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                // The slot is always as wide as the selected (medium) title, so selecting a tab
                // never changes its width and the tabs after it stay where they are.
                Text(title).font(Pulse.font(12, .medium)).hidden()
                    .overlay { Text(title).font(Pulse.font(12, selected ? .medium : .regular)).fixedSize() }
                Text("\(count)").font(Pulse.mono(10.5, .medium)).opacity(alert && !selected ? 1 : 0.6)
                    .foregroundStyle(alert && !selected ? Pulse.red : (selected ? Pulse.background : Pulse.text2))
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 26)
            .foregroundStyle(selected ? Pulse.background : (hovered ? Pulse.text : Pulse.text2))
            .background(selected ? Pulse.text : (hovered ? Pulse.hover : .clear), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(Text("\(title), \(count)"))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

/// The search capsule. Esc clears it.
private struct SearchField: View {
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Pulse.text3).accessibilityHidden(true)
            TextField(String(localized: "Search names, files, labels"), text: $text)
                .textFieldStyle(.plain)
                .font(Pulse.small)
                .focused(focus)
                .onExitCommand { text = ""; focus.wrappedValue = false }
                .accessibilityIdentifier("search-field")
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Pulse.text3) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Pulse.field, in: Capsule())
        .overlay(Capsule().strokeBorder(focus.wrappedValue ? Pulse.green : (hovered ? Pulse.line2.opacity(1.8) : Pulse.line), lineWidth: focus.wrappedValue ? 1.5 : 1))
        .onHover { hovered = $0 }
    }
}

/// Alternative speeds: a capsule that turns green while active, with the reason in its tooltip.
struct AlternativeSpeedToggle: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let manual = app.settings.engine.alternativeSpeedsEnabled
        let effective = app.automation?.isAlternativeSpeedActive ?? manual
        Button { app.settings.engine.alternativeSpeedsEnabled.toggle() } label: {
            Image(systemName: effective ? "tortoise.fill" : "tortoise")
        }
        .buttonStyle(PulseIconButtonStyle(size: 32, tint: effective ? Pulse.green : nil))
        .pulseHelp(effective
              ? String(localized: "Alternative speeds are on (↓ \(TransferFormat.limit(app.settings.engine.alternativeDownloadLimit)), ↑ \(TransferFormat.limit(app.settings.engine.alternativeUploadLimit)))\(manual ? "" : String(localized: ", turned on by a schedule or power policy"))")
              : String(localized: "Switch to alternative speed limits (⇧⌘T)"))
        .accessibilityLabel(Text("Alternative Speeds"))
        .accessibilityIdentifier("toolbar.altspeed")
        .accessibilityValue(effective ? Text("On") : Text("Off"))
    }
}
