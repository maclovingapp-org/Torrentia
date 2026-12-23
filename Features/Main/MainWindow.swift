import SwiftUI
import TorrentiaDomain
import UniformTypeIdentifiers

/// The main window: the library (home) or, when a torrent is opened, its focus view.
struct MainWindow: View {
    /// The main window has one size; it can't be resized, zoomed or made full screen.
    static let size = CGSize(width: 1200, height: 740)
    /// The part of it below the hidden title bar. SwiftUI sizes the window as this plus the title
    /// bar's height, so the height is the window's less the title bar's.
    static let contentSize = CGSize(width: size.width,
                                    height: size.height - NSWindow.frameRect(forContentRect: .zero, styleMask: [.titled]).height)
    /// Status filters reachable from the View menu (⌘1…⌘9).
    static let listedFilters: [StatusFilter] = StatusFilter.allCases.filter { ![.active, .checking, .recentlyAdded].contains($0) }

    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.scenePhase) private var scenePhase
    @SceneStorage("inspectorTab") private var storedTab = InspectorTab.overview.rawValue
    @SceneStorage("sidebarSelection") private var storedSidebar = Data()
    @State private var dropTargeted = false
    @Environment(\.self) private var environment
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var app = app
        @Bindable var store = app.store
        let policy = VisualPolicy(environment: environment)
        ZStack {
            if app.isInspectorPresented, store.selection.count == 1, let id = store.selection.first {
                FocusView(id: id)
                    .transition(.opacity.combined(with: .scale(scale: 0.99)))
            } else {
                HomeView(searchFocus: $searchFocused)
                    .transition(.opacity)
            }
        }
        .animation(policy.animation(.smooth(duration: 0.22)), value: app.isInspectorPresented && store.selection.count == 1)
        // The bar shares the window buttons' row: no title bar above it.
        .ignoresSafeArea(.container, edges: .top)
        .frame(width: MainWindow.contentSize.width, height: MainWindow.contentSize.height)
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $dropTargeted) { providers in
            DropHandler.handle(providers, app: app)
        }
        .overlay { if dropTargeted { DropOverlay() } }
        .pulseSheet(item: $app.presentedSheet) { sheet in
            switch sheet {
            case .addTorrent(let id):
                if let draft = app.add.draft(id) { AddTorrentSheet(draft: draft) } else { Color.clear.frame(width: 1, height: 1) }
            case .addMagnet: AddMagnetSheet()
            case .chooseFolder: ChooseFolderSheet()
            case .moveData(let ids): MoveDataSheet(ids: ids)
            case .locateData(let ids): MoveDataSheet(ids: ids, locate: true)
            case .editTrackers(let id): EditTrackersSheet(torrentID: id)
            case .renameTorrent(let id):
                RenameModal(originalName: app.store.rows[id]?.name ?? "", title: String(localized: "Rename Torrent"),
                            subtitle: String(localized: "Its folder (or single file) is renamed on disk, and the new name shows everywhere in Torrentia.")) {
                    app.renameTorrent(id, to: $0)
                }
            }
        }
        .pulseSheet(item: $app.removalRequest) { request in
            RemoveConfirmationSheet(request: request)
        }
        .pulseSheet(isPresented: Binding(get: { app.updates?.driver.isPresented == true },
                                         set: { if !$0 { app.updates?.driver.close() } })) {
            if let driver = app.updates?.driver { UpdateSheet(driver: driver) }
        }
        // First-run onboarding: the shared Macloving template in its own window, in Pulse style.
        .onChange(of: app.showOnboarding, initial: true) { _, show in
            guard show else { return }
            TorrentiaOnboarding.show(app: app) {
                app.showOnboarding = false
                if !app.isQuitting { app.settings.onboardingCompleted = true }
            }
        }
        .onAppear {
            app.openWindowAction = { id in openWindow(id: id) }
            app.openSettingsAction = { openSettings() }
            if !QAAutomation.isEnabled {
                if let tab = InspectorTab(rawValue: storedTab) { app.inspectorTab = tab }
                if let selection = try? JSONDecoder().decode(SidebarSelection.self, from: storedSidebar) {
                    switch selection {
                    case .tracker: store.sidebar = .status(.all)
                    default: store.sidebar = selection
                    }
                }
            }
        }
        .onChange(of: app.inspectorTab) { _, tab in storedTab = tab.rawValue }
        // Details are for exactly one torrent: anything else returns to the library for real,
        // so the next click on a row doesn't jump into details.
        .onChange(of: store.selection) { _, selection in if selection.count != 1 { app.isInspectorPresented = false } }
        // On the library, a torrent hidden by the filter or search leaves the selection, so menu
        // commands and ⌘⌫ never act on rows you can't see.
        .onChange(of: store.visibleRows.map(\.id)) { _, ids in
            guard !app.isInspectorPresented else { return }
            let visible = Set(ids)
            if !store.selection.isSubset(of: visible) { store.selection.formIntersection(visible) }
        }
        .onChange(of: store.sidebar) { _, selection in storedSidebar = (try? JSONEncoder().encode(selection)) ?? Data() }
        .onChange(of: app.focusSearchRequest) { _, _ in app.isInspectorPresented = false; searchFocused = true }
        // Visible means on screen, focused or not: polling pauses only when the window is fully
        // covered, minimised or the app is in the background.
        .onChange(of: scenePhase) { _, phase in app.isWindowVisible = phase != .background && NSApp.occlusionState.contains(.visible) }
        .onReceive(NotificationCenter.default.publisher(for: .openNetworkHealth)) { _ in openWindow(id: WindowID.networkHealth) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeOcclusionStateNotification)) { _ in
            app.isWindowVisible = NSApp.occlusionState.contains(.visible)
        }
    }
}

/// The library: speed panel on the left, the list on the right, the status line below.
struct HomeView: View {
    /// The speed panel's width and the gutters around it; the top bar lines its tabs up with the list.
    static let panelWidth: CGFloat = 300
    static let gutter: CGFloat = 12

    var searchFocus: FocusState<Bool>.Binding
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            MainTopBar(searchFocus: searchFocus)
            HStack(alignment: .top, spacing: Self.gutter) {
                HomePanel().frame(width: Self.panelWidth)
                VStack(spacing: 0) {
                    BannerStack()
                    Group {
                        switch app.phase {
                        case .failed(let message):
                            EngineFailedView(message: message)
                        case .starting where app.store.isEmpty:
                            VStack(spacing: 12) {
                                PulseDotProgress(value: 0.35, tint: Pulse.green, count: 12).frame(width: 90)
                                Text(String(localized: "Starting the transfer engine…")).font(Pulse.small).foregroundStyle(Pulse.text2)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        default:
                            if app.store.isEmpty {
                                EmptyLibraryView()
                            } else if app.store.visibleRows.isEmpty {
                                NoMatchesView()
                            } else {
                                TorrentListView()
                            }
                        }
                    }
                    // Over the list only, so it never covers the preview player below.
                    .overlay(alignment: .bottom) {
                        if !app.store.selection.isEmpty {
                            SelectionBar()
                                .padding(.bottom, 14)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.smooth(duration: 0.2), value: app.store.selection.isEmpty)
                    if app.player.session != nil {
                        PreviewPlayerView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .pulseCard()
            }
            .padding(.horizontal, Self.gutter)
            StatusBar()
        }
    }
}

struct DropOverlay: View {
    var body: some View {
        ZStack {
            Rectangle().fill(RadialGradient(colors: [Pulse.downloading.opacity(0.18), Pulse.background.opacity(0.82)],
                                            center: .center, startRadius: 40, endRadius: 600))
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Pulse.downloading.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, dash: [8, 6]))
                .padding(18)
            VStack(spacing: 10) {
                DottedGlobe(home: nil).frame(width: 250, height: 220)
                Text(String(localized: "Drop to add")).font(Pulse.font(22))
                Text(String(localized: "Torrent files, magnet links or URLs")).font(Pulse.small).foregroundStyle(Pulse.text2)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum DropHandler {
    @MainActor
    static func handle(_ providers: [NSItemProvider], app: AppModel) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        if url.pathExtension.lowercased() == "torrent" { app.add.open(fileURLs: [url], origin: .user) }
                    }
                }
            } else if provider.canLoadObject(ofClass: URL.self) {
                handled = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in app.add.open(text: url.absoluteString, origin: .user) }
                }
            } else if provider.canLoadObject(ofClass: String.self) {
                handled = true
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text else { return }
                    Task { @MainActor in app.add.open(text: text, origin: .user) }
                }
            }
        }
        return handled
    }
}
