import AppKit
import SwiftUI
import TorrentiaDomain

/// Menu bar commands and keyboard shortcuts. Menu contents are split into small views so
/// SwiftUI's generic types stay shallow.
struct TorrentiaCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .appInfo) { UpdateMenuItem(model: model) }
        CommandGroup(replacing: .newItem) { FileMenuItems(model: model) }
        CommandGroup(after: .textEditing) {
            Button(String(localized: "Find Torrents")) { model.focusSearchRequest += 1 }
                .keyboardShortcut("f")
        }
        CommandMenu(String(localized: "Torrent")) {
            TransferMenuItems(model: model)
            Divider()
            MaintenanceMenuItems(model: model)
            Divider()
            LocationMenuItems(model: model)
            Divider()
            RemovalMenuItems(model: model)
            Divider()
            GlobalMenuItems(model: model)
        }
        CommandGroup(replacing: .sidebar) { ViewMenuItems(model: model) }
        CommandGroup(before: .windowList) { WindowMenuItems() }
        CommandGroup(replacing: .help) { HelpMenuItems() }
    }
}

private struct UpdateMenuItem: View {
    let model: AppModel
    var body: some View {
        Button(String(localized: "Check for Updates…")) { model.updates.checkForUpdates() }
            .disabled(!model.updates.canCheck)
    }
}

private struct FileMenuItems: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(String(localized: "Open Torrent…")) { OpenPanels.chooseTorrents(model) }
            .keyboardShortcut("o")
            .disabled(model.isModalOpen)
        Button(String(localized: "Add Magnet or URL…")) { model.presentedSheet = .addMagnet }
            .keyboardShortcut("l")
            .disabled(model.isModalOpen)
        Button(String(localized: "Create Torrent…")) { openWindow(id: WindowID.creator) }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        Divider()
        Button(String(localized: "Export Diagnostics…")) { Diagnostics.export(model) }
    }
}

private struct TransferMenuItems: View {
    let model: AppModel
    var body: some View {
        Button(String(localized: "Start")) { model.start() }
            .keyboardShortcut("r")
            .disabled(!model.hasSelection)
        Button(String(localized: "Pause")) {
            if TextEditing.isActive { TextEditing.forward(#selector(NSResponder.cancelOperation(_:))) } else { model.pause() }
        }
        .keyboardShortcut(".")
        .disabled(!model.hasSelection)
        Button(String(localized: "Force Start")) { model.forceStart() }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(!model.hasSelection)
    }
}

private struct MaintenanceMenuItems: View {
    let model: AppModel
    var body: some View {
        Button(String(localized: "Verify Local Data")) { model.verify() }
            .keyboardShortcut("v", modifiers: [.command, .option])
            .disabled(!model.hasSelection)
        Button(String(localized: "Ask Trackers for More Peers")) { model.reannounce() }
            .keyboardShortcut("u", modifiers: [.command, .option])
            .disabled(!model.hasSelection)
        QueueMenu(model: model)
    }
}

private struct QueueMenu: View {
    let model: AppModel
    var body: some View {
        Menu(String(localized: "Queue")) {
            Button(String(localized: "Move to Top")) { model.moveInQueue(.top) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button(String(localized: "Move Up")) { model.moveInQueue(.up) }
                .keyboardShortcut(.upArrow, modifiers: [.command])
            Button(String(localized: "Move Down")) { model.moveInQueue(.down) }
                .keyboardShortcut(.downArrow, modifiers: [.command])
            Button(String(localized: "Move to Bottom")) { model.moveInQueue(.bottom) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
        }
        .disabled(!model.hasSelection)
    }
}

private struct LocationMenuItems: View {
    let model: AppModel
    var body: some View {
        Button(String(localized: "Reveal in Finder")) { model.revealInFinder() }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!model.hasSelection)
        Button(String(localized: "Copy Magnet Link")) { model.copyMagnetLinks() }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!model.hasSelection)
        Button(String(localized: "Copy Info Hash")) { model.copyInfoHashes() }
            .keyboardShortcut("c", modifiers: [.command, .option, .shift])
            .disabled(!model.hasSelection)
        Button(String(localized: "Move Data…")) { model.presentedSheet = .moveData(model.targetIDs) }
            .disabled(!model.hasSelection || model.isModalOpen)
    }
}

private struct RemovalMenuItems: View {
    let model: AppModel
    var body: some View {
        Button(String(localized: "Remove from Torrentia…")) {
            if TextEditing.isActive { TextEditing.forward(#selector(NSResponder.deleteToBeginningOfLine(_:))) }
            else { model.requestRemoval(deleteData: false) }
        }
        .keyboardShortcut(.delete)
        .disabled(!model.hasSelection || model.isModalOpen)
        Button(String(localized: "Remove and Move Data to Trash…")) { model.requestRemoval(deleteData: true) }
            .keyboardShortcut(.delete, modifiers: [.command, .option])
            .disabled(!model.hasSelection || model.isModalOpen)
    }
}

private struct GlobalMenuItems: View {
    let model: AppModel
    var body: some View {
        Button(String(localized: "Start All")) { model.startAll() }
            .keyboardShortcut("r", modifiers: [.command, .option, .shift])
        Button(String(localized: "Pause All")) { model.pauseAll() }
            .keyboardShortcut(".", modifiers: [.command, .option])
        Toggle(String(localized: "Alternative Speeds"), isOn: Binding(
            get: { model.settings.engine.alternativeSpeedsEnabled },
            set: { model.settings.engine.alternativeSpeedsEnabled = $0 }))
            .keyboardShortcut("t", modifiers: [.command, .shift])
    }
}

private struct ViewMenuItems: View {
    let model: AppModel
    var body: some View {
        Button(model.isInspectorPresented ? String(localized: "Back to Library") : String(localized: "Show Details")) {
            model.isInspectorPresented.toggle()
        }
        .keyboardShortcut("i", modifiers: [.command, .option])
        .disabled(!model.isInspectorPresented && model.store.selection.count != 1)
        Picker(String(localized: "Row Density"), selection: Binding(get: { model.settings.rowDensity },
                                                                   set: { model.settings.rowDensity = $0 })) {
            ForEach(AppSettings.RowDensity.allCases) { Text($0.title).tag($0) }
        }
        Divider()
        FilterMenuItems(model: model)
        Divider()
    }
}

private struct FilterMenuItems: View {
    let model: AppModel
    var body: some View {
        ForEach(Array(MainWindow.listedFilters.prefix(9).enumerated()), id: \.element) { index, filter in
            Button(filter.title) { model.store.sidebar = .status(filter) }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command])
        }
    }
}

struct WindowMenuItems: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(WindowMenuItems.mainWindowTitle) { openWindow(id: WindowID.main) }
            .keyboardShortcut("0", modifiers: [.command])
        Button(String(localized: "Activity")) { openWindow(id: WindowID.activity) }
            .keyboardShortcut("0", modifiers: [.command, .option])
        Button(String(localized: "RSS Feeds")) { openWindow(id: WindowID.rss) }
            .keyboardShortcut("f", modifiers: [.command, .option])
        Button(String(localized: "Network Health")) { openWindow(id: WindowID.networkHealth) }
            .keyboardShortcut("n", modifiers: [.command, .option])
        Button(String(localized: "Log")) { openWindow(id: WindowID.log) }
            .keyboardShortcut("l", modifiers: [.command, .option])
        Divider()
    }
}

extension WindowMenuItems {
    static let mainWindowTitle = String(localized: "Torrentia Window")
}

private struct HelpMenuItems: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(String(localized: "Torrentia Help")) { openWindow(id: WindowID.help) }
            .keyboardShortcut("?", modifiers: [.command])
        Button(String(localized: "Third-Party Notices")) {
            if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") { NSWorkspace.shared.open(url) }
        }
    }
}

/// Keeps standard text-editing shortcuts working when a text field has focus.
enum TextEditing {
    @MainActor static var isActive: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        return responder is NSText || responder is NSTextView
    }

    @MainActor static func forward(_ selector: Selector) {
        NSApp.sendAction(selector, to: nil, from: nil)
    }
}
