import SwiftUI
import TorrentiaDomain
import TorrentiaEngine
import TorrentiaPersistence

// MARK: - Add magnet link

struct AddMagnetSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.pulseDismiss) private var dismiss
    @State private var text = ""

    private var inputs: [TorrentInput] { TorrentInput.extractAll(from: text) }
    private var rejectedHTTP: Bool {
        inputs.contains { if case .remoteTorrent(let url) = $0 { return url.scheme?.lowercased() == "http" }; return false }
    }

    var body: some View {
        PulseModalCard(width: 520) {
            VStack(alignment: .leading, spacing: 16) {
                PulseModalHeader(title: String(localized: "Add a magnet link"),
                                 subtitle: String(localized: "Paste one or more magnet links or HTTPS links to .torrent files, one per line."))
                PulseTextArea(text: $text, minHeight: 110, autofocus: true)
                    .accessibilityIdentifier("magnet.input")
                    .accessibilityLabel(Text("Magnet links or URLs"))
                validation
                    .accessibilityIdentifier("magnet.validation")
                PulseModalFooter(hint: nil) {
                    Button(String(localized: "Paste")) {
                        if let s = NSPasteboard.general.string(forType: .string) { text = s }
                    }
                    .buttonStyle(.pulseGhost)
                    Spacer()
                    Button(String(localized: "Cancel")) { dismiss() }
                    Button(String(localized: "Add")) {
                        let value = text
                        dismiss()
                        app.add.open(text: value, origin: .user)
                    }
                    .buttonStyle(.pulsePrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(inputs.isEmpty)
                    .accessibilityIdentifier("magnet.add")
                }
            }
        }
        .onAppear {
            if let s = NSPasteboard.general.string(forType: .string), !TorrentInput.extractAll(from: s).isEmpty { text = s }
        }
    }

    @ViewBuilder
    private var validation: some View {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            SheetStatusLine(text: String(localized: "Waiting for a link"), symbol: "link", tint: Pulse.text3)
        } else if inputs.isEmpty {
            SheetStatusLine(text: String(localized: "No magnet link or torrent URL recognised."), symbol: "xmark.circle", tint: Pulse.red)
        } else if rejectedHTTP {
            SheetStatusLine(text: String(localized: "Plain HTTP links aren’t allowed; use HTTPS."), symbol: "lock.slash", tint: Pulse.amber)
        } else {
            SheetStatusLine(text: inputs.count == 1 ? String(localized: "1 item ready to add") : String(localized: "\(inputs.count) items ready to add"),
                            symbol: "checkmark.circle", tint: Pulse.green)
        }
    }
}

// MARK: - Choose the default download folder

struct ChooseFolderSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.pulseDismiss) private var dismiss
    @State private var free: Int64?

    var body: some View {
        PulseModalCard(width: 470) {
            VStack(alignment: .leading, spacing: 16) {
                PulseModalHeader(title: String(localized: "Choose a download folder"),
                                 subtitle: String(localized: "Torrentia only uses folders you choose. Pick where new downloads go; you can change it any time in Settings."))
                if let path = app.downloadFolderPath {
                    FolderField(title: String(localized: "Current"),
                                path: app.isUsingFallbackFolder ? String(localized: "Torrentia’s own folder (limited)") : FolderDisplay.short(path),
                                free: free)
                }
                PulseModalFooter {
                    Button(String(localized: "Not Now")) { dismiss() }
                    Button(String(localized: "Choose Folder…")) {
                        dismiss()
                        // The Finder chooser grants the sandbox access to the folder, so it stays.
                        DispatchQueue.main.async {
                            if let url = OpenPanels.chooseFolder(message: String(localized: "Choose where Torrentia saves downloads")) {
                                Task { await app.setDefaultDownloadFolder(url) }
                            }
                        }
                    }
                    .buttonStyle(.pulsePrimary)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .task {
            if let path = app.downloadFolderPath { free = await FolderDisplay.freeBytes(path) }
        }
    }
}

// MARK: - Move data

struct MoveDataSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.pulseDismiss) private var dismiss
    let ids: [TorrentID]
    /// Locate instead of move: point the torrents at data already in the chosen folder.
    var locate = false
    @State private var destination: URL?
    @State private var sourceFree: Int64?
    @State private var destinationFree: Int64?
    @State private var choosing = false

    private var sources: [String] {
        Array(Set(ids.compactMap { app.store.rows[$0]?.snapshot.savePath })).sorted()
    }

    private var title: String {
        if ids.count == 1, let name = app.store.rows[ids[0]]?.name {
            return locate ? String(localized: "Locate Data for “\(name)”") : String(localized: "Move “\(name)”")
        }
        return locate ? String(localized: "Locate Data for \(ids.count) torrents") : String(localized: "Move \(ids.count) torrents")
    }

    var body: some View {
        PulseModalCard(width: 480) {
            VStack(alignment: .leading, spacing: 14) {
                PulseModalHeader(title: title,
                                 subtitle: locate
                                    ? String(localized: "Choose the folder that already holds the downloaded data. Nothing is moved; Torrentia checks what it finds there.")
                                    : String(localized: "The files move to the new folder, then transfers continue from there. Files already at the destination are kept."))
                FolderField(title: String(localized: "From"),
                            path: sources.count == 1 ? FolderDisplay.short(sources[0]) : String(localized: "\(sources.count) folders"),
                            free: sources.count == 1 ? sourceFree : nil)
                FolderField(title: String(localized: "To"),
                            path: destination.map { FolderDisplay.short($0.path) } ?? String(localized: "No folder chosen"),
                            free: destination == nil ? nil : destinationFree,
                            highlighted: destination != nil,
                            dimmed: destination == nil) {
                    Button(String(localized: "Choose…")) { choosing.toggle() }
                        .buttonStyle(PulseButtonStyle(compact: true))
                        .pulsePopover(isPresented: $choosing) {
                            FolderChoiceList(bookmarks: app.bookmarks, current: destination?.path,
                                             otherMessage: String(localized: "Choose the new location")) { url in
                                destination = url
                            }
                        }
                        .accessibilityIdentifier("move.choose")
                }
                PulseModalFooter {
                    Button(String(localized: "Cancel")) { dismiss() }
                    Button(locate ? String(localized: "Use Folder") : String(localized: "Move")) {
                        if let destination {
                            if locate { app.locateData(ids, in: destination) } else { app.moveData(ids, to: destination) }
                        }
                        dismiss()
                    }
                    .buttonStyle(.pulsePrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(destination == nil)
                }
            }
        }
        .task {
            if sources.count == 1 { sourceFree = await FolderDisplay.freeBytes(sources[0]) }
        }
        .onChange(of: destination) { _, url in
            destinationFree = nil
            guard let url else { return }
            Task { destinationFree = await FolderDisplay.freeBytes(url.path) }
        }
    }
}

// MARK: - Edit trackers

struct EditTrackersSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.pulseDismiss) private var dismiss
    let torrentID: TorrentID
    @State private var text = ""
    @State private var seedsText = ""
    @State private var originalSeeds: [String] = []
    @State private var loaded = false

    var body: some View {
        let entries = TorrentCreationRequest.parseTrackerTiers(text)
        let invalid = entries.filter { !["http", "https", "udp", "wss"].contains(URL(string: $0.url)?.scheme?.lowercased() ?? "") }
        let seeds = WebSeedList.parse(seedsText)
        let invalidSeeds = seeds.filter { !WebSeedList.isValid($0) }
        PulseModalCard(width: 560) {
            VStack(alignment: .leading, spacing: 16) {
                PulseModalHeader(title: String(localized: "Edit trackers and web seeds"),
                                 subtitle: String(localized: "One tracker per line. Separate tiers with a blank line; trackers in the same tier are tried in order."))
                PulseTextArea(text: $text, minHeight: 170)
                    .accessibilityIdentifier("trackers.input")
                    .accessibilityLabel(Text("Tracker URLs"))
                if !invalid.isEmpty {
                    SheetStatusLine(text: String(localized: "\(invalid.count) line(s) aren’t valid tracker URLs."),
                                    symbol: "exclamationmark.triangle", tint: Pulse.amber)
                } else {
                    SheetStatusLine(text: entries.count == 1 ? String(localized: "1 tracker") : String(localized: "\(entries.count) trackers"),
                                    symbol: "antenna.radiowaves.left.and.right", tint: Pulse.text3)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(localized: "Web seeds")).pulseLabelStyle()
                    Text(String(localized: "HTTP or HTTPS servers that also have the files. One per line."))
                        .font(Pulse.small).foregroundStyle(Pulse.text3)
                    PulseTextArea(text: $seedsText, minHeight: 70)
                        .accessibilityIdentifier("webseeds.input")
                        .accessibilityLabel(Text("Web seed URLs"))
                    if !invalidSeeds.isEmpty {
                        SheetStatusLine(text: String(localized: "\(invalidSeeds.count) line(s) aren’t valid web seed URLs."),
                                        symbol: "exclamationmark.triangle", tint: Pulse.amber)
                    }
                }
                PulseModalFooter {
                    Button(String(localized: "Cancel")) { dismiss() }
                    Button(String(localized: "Save")) {
                        let change = WebSeedList.diff(old: originalSeeds, new: seeds)
                        Task {
                            await app.engine.replaceTrackers(torrentID, entries)
                            for url in change.removed { await app.engine.removeWebSeed(torrentID, url) }
                            for url in change.added { await app.engine.addWebSeed(torrentID, url) }
                        }
                        dismiss()
                    }
                    .buttonStyle(.pulsePrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!invalid.isEmpty || !invalidSeeds.isEmpty)
                }
            }
        }
        .task {
            guard !loaded else { return }
            loaded = true
            let trackers = await app.engine.trackers(torrentID) ?? []
            var lines: [String] = []
            var lastTier: Int?
            for t in trackers.sorted(by: { $0.tier < $1.tier }) {
                if let lastTier, lastTier != t.tier { lines.append("") }
                lines.append(t.url)
                lastTier = t.tier
            }
            text = lines.joined(separator: "\n")
            originalSeeds = await app.engine.webSeeds(torrentID)
            seedsText = originalSeeds.joined(separator: "\n")
        }
    }
}

// MARK: - Remove

/// Removal confirmation: keep the files (default) or move them to the Trash. Return never
/// removes; the Remove button has to be clicked (or pressed with Space when focused).
struct RemoveConfirmationSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.pulseDismiss) private var dismiss
    let request: RemovalRequest
    @State private var deleteData: Bool

    init(request: RemovalRequest) {
        self.request = request
        _deleteData = State(initialValue: request.deleteData)
    }

    var body: some View {
        PulseModalCard(width: 480) {
            VStack(alignment: .leading, spacing: 16) {
                PulseModalHeader(title: title, subtitle: subtitle)
                VStack(spacing: 8) {
                    RemoveChoiceCard(title: String(localized: "Keep the downloaded files"),
                                     detail: String(localized: "Only the torrents leave the list. You can add them again later to resume seeding."),
                                     selected: !deleteData) { deleteData = false }
                    RemoveChoiceCard(title: String(localized: "Move the files to the Trash"),
                                     detail: String(localized: "\(TransferFormat.bytes(request.totalBytes)). You can restore them from the Trash until you empty it."),
                                     selected: deleteData, destructive: true) { deleteData = true }
                }
                if deleteData && !request.destinations.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(localized: "Data location")).pulseLabelStyle()
                        ForEach(request.destinations, id: \.self) { path in
                            Text(FolderDisplay.short(path)).font(Pulse.mono(11)).foregroundStyle(Pulse.text2)
                                .lineLimit(1).truncationMode(.middle)
                                .pulseHelp(path)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("remove.destination")
                }
                PulseModalFooter(hint: nil) {
                    if !request.deleteData {
                        Toggle(String(localized: "Don’t ask again"), isOn: Binding(get: { !app.settings.confirmBeforeRemoving },
                                                                                     set: { app.settings.confirmBeforeRemoving = !$0 }))
                            .toggleStyle(.pulseCheckbox)
                            .font(Pulse.small)
                            .fixedSize()
                            .pulseHelp(String(localized: "Removing without the files won’t ask first. Moving files to the Trash always asks."))
                    }
                    Spacer()
                    Button(String(localized: "Cancel")) { app.removalRequest = nil; dismiss() }
                        .accessibilityIdentifier("remove.cancel")
                    Button(removeTitle) {
                        var final = request
                        final.deleteData = deleteData
                        app.performRemoval(final)
                        dismiss()
                    }
                    .buttonStyle(.pulseDestructive)
                    .accessibilityIdentifier(deleteData ? "remove.confirmWithData" : "remove.confirm")
                }
            }
        }
        .accessibilityIdentifier(request.deleteData ? "removeWithDataSheet" : "removeSheet")
    }

    private var removeTitle: String {
        guard deleteData else { return String(localized: "Remove") }
        return request.torrentIDs.count == 1 ? String(localized: "Move to Trash") : String(localized: "Move \(request.torrentIDs.count) to Trash")
    }

    private var title: String {
        let n = request.torrentIDs.count
        return n == 1 ? String(localized: "Remove “\(request.names.first ?? "")”?") : String(localized: "Remove \(n) torrents?")
    }

    private var subtitle: String? {
        guard request.names.count > 1 else { return nil }
        let shown = request.names.prefix(3).joined(separator: ", ")
        return request.names.count > 3 ? String(localized: "\(shown) and \(request.names.count - 3) more") : shown
    }
}

/// One radio card in the removal choice.
private struct RemoveChoiceCard: View {
    let title: String
    let detail: String
    let selected: Bool
    var destructive = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Pulse.Radius.field + 2, style: .continuous)
        let ring = destructive ? Pulse.red : Pulse.green
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle().strokeBorder(selected ? ring : Pulse.text3, lineWidth: selected ? 5 : 1.5)
                }
                .frame(width: 16, height: 16)
                .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Pulse.body).foregroundStyle(Pulse.text)
                    Text(detail).font(Pulse.caption).foregroundStyle(Pulse.text3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(hovered ? Pulse.hover : Pulse.field, in: shape)
            .overlay(shape.strokeBorder(selected ? ring : Pulse.fieldLine, lineWidth: selected ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Shared pieces for these sheets

/// A one-line status with a symbol, so colour never carries the meaning alone.
struct SheetStatusLine: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(Pulse.small)
        .foregroundStyle(tint)
        .accessibilityElement(children: .combine)
    }
}

/// A multi-line text box in the Pulse field look, with a green ring while focused.
struct PulseTextArea: View {
    @Binding var text: String
    var minHeight: CGFloat = 110
    /// Grows with the text up to this, then scrolls; keeps modals from filling the window.
    var maxHeight: CGFloat = 220
    var autofocus = false
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous)
        TextEditor(text: $text)
            .font(Pulse.mono(12))
            .foregroundStyle(Pulse.text)
            .scrollContentBackground(.hidden)
            .writingToolsBehavior(.disabled)
            .autocorrectionDisabled()
            .focused($focused)
            .padding(8)
            .frame(minHeight: minHeight, maxHeight: max(minHeight, maxHeight))
            .background(Pulse.field, in: shape)
            .overlay(shape.strokeBorder(focused ? Pulse.green : (hovered ? Pulse.line2.opacity(1.8) : Pulse.fieldLine), lineWidth: focused ? 1.5 : 1))
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: focused)
            .onAppear { if autofocus { DispatchQueue.main.async { focused = true } } }
    }
}

/// A read-only folder field: an uppercase label, the path and its free space, with an optional
/// trailing button.
struct FolderField<Trailing: View>: View {
    let title: String
    let path: String
    var free: Int64?
    var highlighted = false
    var dimmed = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Pulse.Radius.field + 2, style: .continuous)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).pulseLabelStyle()
                HStack(spacing: 0) {
                    Text(path).foregroundStyle(dimmed ? Pulse.text3 : Pulse.text).lineLimit(1).truncationMode(.middle)
                    if let free {
                        Text(" · ").foregroundStyle(Pulse.text3)
                        Text(String(localized: "\(TransferFormat.bytes(free)) free"))
                            .foregroundStyle(free < 1_073_741_824 ? Pulse.red : Pulse.text2)
                            .fixedSize()
                    }
                }
                .font(Pulse.body)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Pulse.field, in: shape)
        .overlay(shape.strokeBorder(highlighted ? Pulse.green.opacity(0.7) : Pulse.fieldLine, lineWidth: highlighted ? 1.5 : 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
    }
}

extension FolderField where Trailing == EmptyView {
    init(title: String, path: String, free: Int64?, highlighted: Bool = false, dimmed: Bool = false) {
        self.init(title: title, path: path, free: free, highlighted: highlighted, dimmed: dimmed) { EmptyView() }
    }
}

enum FolderDisplay {
    /// The user's real home folder (the sandbox points `NSHomeDirectory` at the container).
    static let home: String = {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }()

    /// "~/Downloads/Linux" for paths in the home folder, "Corsair › Downloads" for other volumes.
    static func short(_ path: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        if path.hasPrefix("/Volumes/") {
            return path.dropFirst("/Volumes/".count).split(separator: "/").joined(separator: " › ")
        }
        return path
    }

    static func isExternal(_ path: String) -> Bool { path.hasPrefix("/Volumes/") }

    /// Free space on the volume holding `path`, read off the main thread.
    static func freeBytes(_ path: String) async -> Int64? {
        await Task.detached(priority: .utility) {
            let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return values?.volumeAvailableCapacityForImportantUsage
        }.value
    }
}

/// The folder picker popup: the label's remembered folder, recent folders Torrentia already has
/// permission for, and "Other folder…", which opens the Finder chooser (the sandbox needs it).
struct FolderChoiceList: View {
    struct Choice: Identifiable, Hashable {
        let id: String      // bookmark key
        let path: String
        var free: Int64?
    }

    let bookmarks: BookmarkStore
    var labelName: String? = nil
    var labelKey: String? = nil
    var current: String?
    let otherMessage: String
    let onChoose: (URL) -> Void
    @Environment(\.pulseDismiss) private var dismiss
    @State private var labelChoice: Choice?
    @State private var recents: [Choice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let labelChoice, let labelName {
                Text(String(localized: "For the \(labelName) label")).pulseLabelStyle().padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 2)
                row(labelChoice, note: String(localized: "remembered for \(labelName)"))
            }
            if !recents.isEmpty {
                Text(String(localized: "Recent")).pulseLabelStyle().padding(.horizontal, 10).padding(.top, labelChoice == nil ? 4 : 8).padding(.bottom, 2)
                ForEach(recents) { row($0, note: nil) }
            }
            if labelChoice != nil || !recents.isEmpty {
                Rectangle().fill(Pulse.line).frame(height: 1).padding(.vertical, 5).padding(.horizontal, 6)
            }
            Button {
                dismiss()
                let message = otherMessage
                let start = current.map { URL(fileURLWithPath: $0) }
                let choose = onChoose
                DispatchQueue.main.async {
                    if let url = OpenPanels.chooseFolder(message: message, startingAt: start) { choose(url) }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(String(localized: "Other folder…")).font(Pulse.body)
                        Text(String(localized: "Opens the Finder chooser")).font(Pulse.caption).foregroundStyle(Pulse.text3)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Pulse.green)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(PulseRowButtonStyle(radius: 8))
            .accessibilityIdentifier("folder.other")
        }
        .frame(width: 320, alignment: .leading)
        .padding(-8)
        .task { await load() }
    }

    private func row(_ choice: Choice, note: String?) -> some View {
        let isCurrent = choice.path == current
        let detail = [note, choice.free.map { String(localized: "\(TransferFormat.bytes($0)) free") },
                      FolderDisplay.isExternal(choice.path) ? String(localized: "external") : nil]
            .compactMap { $0 }.joined(separator: " · ")
        return Button {
            Task {
                if let url = try? await bookmarks.access(choice.id) { onChoose(url) }
                dismiss()
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: FolderDisplay.isExternal(choice.path) ? "externaldrive" : "folder")
                    .font(.system(size: 12)).foregroundStyle(Pulse.text2).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(FolderDisplay.short(choice.path)).font(Pulse.body).foregroundStyle(Pulse.text)
                        .lineLimit(1).truncationMode(.middle)
                    if !detail.isEmpty { Text(detail).font(Pulse.caption).foregroundStyle(Pulse.text3).lineLimit(1) }
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Pulse.green)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PulseRowButtonStyle(radius: 8, selected: isCurrent))
        .pulseHelp(choice.path)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func load() async {
        let all = await bookmarks.all
        var label: Choice?
        if let labelKey, let record = all.first(where: { $0.id == labelKey }) {
            label = Choice(id: record.id, path: record.path)
        }
        var seen = Set<String>()
        if let label { seen.insert(label.path) }
        var list: [Choice] = []
        for record in all.reversed() where record.role == .downloadFolder || record.role == .movedData {
            guard !seen.contains(record.path) else { continue }
            seen.insert(record.path)
            list.append(Choice(id: record.id, path: record.path))
            if list.count == 5 { break }
        }
        labelChoice = label
        recents = list
        if let path = label?.path, let free = await FolderDisplay.freeBytes(path) { labelChoice?.free = free }
        for index in recents.indices {
            if let free = await FolderDisplay.freeBytes(recents[index].path) { recents[index].free = free }
        }
    }
}
