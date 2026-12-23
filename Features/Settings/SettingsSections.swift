import AppKit
import SwiftUI
import UniformTypeIdentifiers
import TorrentiaDomain
import TorrentiaEngine

// MARK: - General

struct GeneralSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        SettingsPage {
            SettingsGroup(footer: String(localized: "Removing a torrent together with its data always asks first.")) {
                SettingsSwitch(String(localized: "Keep transferring after the main window closes"), isOn: $app.settings.keepRunningInBackground)
                SettingsSwitch(String(localized: "Show Torrentia in the menu bar"), isOn: $app.settings.showMenuBarItem)
                    .accessibilityIdentifier("settings.menuBar")
                SettingsSwitch(String(localized: "Show download and upload speeds on the Dock icon"), isOn: $app.settings.showSpeedsInDock)
                    .accessibilityIdentifier("settings.dockSpeeds")
                SettingsSwitch(String(localized: "Resume transfers from the previous session"), isOn: $app.settings.resumePreviousSession)
                SettingsSwitch(String(localized: "Ask before removing torrents"), isOn: $app.settings.confirmBeforeRemoving)
                SettingsSwitch(String(localized: "Ask before quitting while torrents are transferring"), isOn: $app.settings.confirmQuitWithActiveTransfers)
                SettingsSwitch(String(localized: "Count downloads that finish in the background on the Dock icon"),
                               isOn: $app.settings.badgeFinishedDownloads)
            }
            DefaultAppGroup()
            SettingsGroup(title: String(localized: "Appearance")) {
                SettingsRow(title: String(localized: "Row density")) {
                    PulseSegmented(selection: $app.settings.rowDensity,
                                   options: AppSettings.RowDensity.allCases.map { (value: $0, title: $0.title) })
                        .accessibilityLabel(Text("Row density"))
                        .accessibilityIdentifier("settings.density")
                }
            }
        }
    }
}

// MARK: - Downloads

struct DownloadSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        SettingsPage {
            SettingsGroup(title: String(localized: "Default folder")) {
                SettingsRow(title: String(localized: "Save downloads to"),
                            hint: app.isUsingFallbackFolder ? String(localized: "Torrentia’s own folder (limited)") : (app.downloadFolderPath ?? "–")) {
                    Button(String(localized: "Choose…")) {
                        if let url = OpenPanels.chooseFolder(message: String(localized: "Choose where Torrentia saves downloads")) {
                            Task { await app.setDefaultDownloadFolder(url) }
                        }
                    }
                    .buttonStyle(.settingsCompact)
                    .accessibilityIdentifier("settings.chooseFolder")
                }
                if app.isUsingFallbackFolder {
                    SettingsWarning(text: String(localized: "No folder has been granted yet. Downloads go inside Torrentia’s sandbox container until you choose one."))
                }
            }
            SettingsGroup(title: String(localized: "Unfinished downloads"),
                          footer: String(localized: "Torrents download into the unfinished folder and move to their destination when done. Files already at the destination are checked where they are.")) {
                SettingsSwitch(String(localized: "Keep unfinished downloads in a separate folder"), isOn: $app.settings.incompleteFolderEnabled)
                SettingsRow(title: String(localized: "Unfinished folder"),
                            hint: app.incompleteFolderPath.map { FolderDisplay.short($0) } ?? String(localized: "None")) {
                    Button(String(localized: "Choose…")) {
                        if let url = OpenPanels.chooseFolder(message: String(localized: "Choose a folder for unfinished downloads")) {
                            Task {
                                if let record = try? await app.bookmarks.remember(url, role: .downloadFolder, key: "incomplete-folder") {
                                    app.settings.incompleteFolderBookmark = record.id
                                    await app.resolveIncompleteFolder()
                                }
                            }
                        }
                    }
                    .buttonStyle(.settingsCompact)
                }
                if app.settings.incompleteFolderEnabled && app.incompleteFolderPath == nil {
                    SettingsWarning(text: String(localized: "Choose a folder. Until then, downloads go straight to their destination."))
                }
                SettingsSwitch(String(localized: "Add “.part” to unfinished files"),
                               hint: String(localized: "Other apps won’t open a file until it’s complete."),
                               isOn: $app.settings.partSuffixEnabled)
            }
            SettingsGroup(title: String(localized: "Adding torrents")) {
                SettingsSwitch(String(localized: "Review files before adding torrent files"), isOn: $app.settings.showAddSheetForFiles)
                if app.settings.showAddSheetForFiles {
                    SettingsSwitch(String(localized: "Only for torrents with more than one file"), isOn: $app.settings.showAddSheetOnlyForMultipleFiles)
                }
                SettingsSwitch(String(localized: "Review options before adding magnet links"), isOn: $app.settings.showAddSheetForMagnets)
                SettingsSwitch(String(localized: "Add torrents paused"), isOn: $app.settings.startTorrentsPaused)
                SettingsSwitch(String(localized: "Move the .torrent file to the Trash after adding it"), isOn: $app.settings.trashTorrentFileAfterAdding)
                SettingsSwitch(String(localized: "Pre-allocate disk space"),
                               hint: String(localized: "Reserves the full size up front. Slower to start and uses space immediately; off by default."),
                               isOn: $app.settings.engine.preallocateFiles)
            }
            AutoLabelRulesGroup()
            SettingsGroup(title: String(localized: "Watched folder"),
                          footer: app.settings.trashTorrentFileAfterAdding
                            ? String(localized: "Added files are moved to the Trash. Torrents added this way start paused if the Security Center flags anything.")
                            : String(localized: "Added files are moved into an “Added” subfolder so they aren’t added twice. Torrents added this way start paused if the Security Center flags anything.")) {
                SettingsSwitch(String(localized: "Add torrent files placed in a folder automatically"), isOn: $app.settings.watchedFolderEnabled)
                SettingsRow(title: String(localized: "Folder"),
                            hint: app.settings.watchedFolderBookmark.map { _ in String(localized: "Chosen") } ?? String(localized: "None")) {
                    Button(String(localized: "Choose…")) {
                        if let url = OpenPanels.chooseFolder(message: String(localized: "Choose a folder to watch for .torrent files")) {
                            Task {
                                if let record = try? await app.bookmarks.remember(url, role: .watchedFolder, key: "watched-folder") {
                                    app.settings.watchedFolderBookmark = record.id
                                }
                            }
                        }
                    }
                    .buttonStyle(.settingsCompact)
                }
            }
            SettingsGroup(title: String(localized: "Power")) {
                SettingsSwitch(String(localized: "Prevent idle sleep while downloading"),
                               hint: String(localized: "Uses the narrowest macOS power assertion and releases it as soon as nothing is downloading. The display can still sleep."),
                               isOn: $app.settings.preventSleepWhileDownloading)
            }
        }
    }
}

// MARK: - Bandwidth

struct BandwidthSettings: View {
    @Environment(AppModel.self) private var app
    @State private var editingGroup: BandwidthGroup?

    var body: some View {
        @Bindable var app = app
        SettingsPage {
            SettingsGroup(title: String(localized: "Normal limits")) {
                SpeedLimitField(title: String(localized: "Download"), bytesPerSecond: $app.settings.engine.downloadLimit)
                SpeedLimitField(title: String(localized: "Upload"), bytesPerSecond: $app.settings.engine.uploadLimit)
            }
            SettingsGroup(title: String(localized: "Alternative limits"),
                          footer: String(localized: "Switch quickly from the toolbar, the status bar or ⇧⌘T. Schedules and battery rules can switch them automatically.")) {
                SettingsSwitch(String(localized: "Use alternative speeds now"), isOn: $app.settings.engine.alternativeSpeedsEnabled)
                SpeedLimitField(title: String(localized: "Download"), bytesPerSecond: $app.settings.engine.alternativeDownloadLimit)
                SpeedLimitField(title: String(localized: "Upload"), bytesPerSecond: $app.settings.engine.alternativeUploadLimit)
            }
            SettingsGroup {
                SettingsSwitch(String(localized: "Apply limits to peers on the local network"), isOn: $app.settings.engine.limitLocalPeers)
            }
            ScheduleEditor(schedule: $app.settings.schedule,
                           footer: app.automation?.scheduleMode.map { String(localized: "Active now: \($0.title)") }
                               ?? String(localized: "Rules use this Mac’s time zone. The most restrictive matching rule wins."))
            SettingsGroup(title: String(localized: "Bandwidth groups"),
                          footer: String(localized: "Torrents in a group share its limit. Assign groups from the torrent’s context menu or the Options inspector.")) {
                ForEach(app.settings.groups) { group in
                    HStack(spacing: 10) {
                        Image(systemName: "speedometer").font(.system(size: 12)).foregroundStyle(Pulse.text2).accessibilityHidden(true)
                        Text(group.name).font(Pulse.body).foregroundStyle(Pulse.text).lineLimit(1)
                        Spacer(minLength: 8)
                        Text("↓ \(TransferFormat.limit(group.downloadLimit))  ↑ \(TransferFormat.limit(group.uploadLimit))")
                            .font(Pulse.mono(11.5)).foregroundStyle(Pulse.text2)
                        Button(String(localized: "Edit")) { editingGroup = group }
                            .buttonStyle(.settingsCompact)
                        Button {
                            app.settings.groups.removeAll { $0.id == group.id }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(PulseIconButtonStyle(size: 28, tint: Pulse.red))
                        .accessibilityLabel(Text("Delete \(group.name)"))
                        .pulseHelp(String(localized: "Delete this group"))
                    }
                    .accessibilityElement(children: .contain)
                }
                Button { editingGroup = BandwidthGroup(name: "") } label: {
                    Label(String(localized: "Add Group…"), systemImage: "plus").labelStyle(.titleAndIcon)
                }
                .buttonStyle(.settingsCompact)
            }
        }
        .pulseSheet(item: $editingGroup) { group in
            GroupEditor(group: group) { saved in
                if let i = app.settings.groups.firstIndex(where: { $0.id == saved.id }) { app.settings.groups[i] = saved }
                else { app.settings.groups.append(saved) }
            }
        }
    }
}

struct GroupEditor: View {
    @State var group: BandwidthGroup
    let onSave: (BandwidthGroup) -> Void
    @Environment(\.pulseDismiss) private var dismiss

    private var isNew: Bool { group.name.isEmpty }
    private var canSave: Bool { !group.name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        PulseModalCard(width: 440) {
            VStack(alignment: .leading, spacing: 18) {
                PulseModalHeader(title: String(localized: "Bandwidth Group"),
                                 subtitle: String(localized: "Torrents in this group share these limits. 0 means unlimited."))
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "Name")).pulseLabelStyle()
                    PulseTextField(prompt: String(localized: "For example, Linux images"), text: $group.name,
                                   onSubmit: { if canSave { onSave(group); dismiss() } })
                        .accessibilityLabel(Text("Name"))
                }
                PulseGroup {
                    SpeedLimitField(title: String(localized: "Download"), bytesPerSecond: $group.downloadLimit)
                    SpeedLimitField(title: String(localized: "Upload"), bytesPerSecond: $group.uploadLimit)
                }
                PulseModalFooter {
                    Button(String(localized: "Cancel")) { dismiss() }
                        .buttonStyle(.pulse)
                    Button(String(localized: "Save")) { onSave(group); dismiss() }
                        .buttonStyle(.pulsePrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSave)
                }
            }
        }
    }
}

// MARK: - Schedule

struct ScheduleEditor: View {
    @Binding var schedule: BandwidthSchedule
    var footer: String? = nil

    var body: some View {
        SettingsGroup(title: String(localized: "Schedule"), footer: footer) {
            SettingsSwitch(String(localized: "Use a bandwidth schedule"), isOn: $schedule.isEnabled)
                .accessibilityIdentifier("settings.schedule.enabled")
            if schedule.isEnabled {
                ScheduleWeekGrid(schedule: schedule)
                ForEach($schedule.rules) { $rule in
                    ScheduleRuleEditor(rule: $rule) { schedule.rules.removeAll { $0.id == rule.id } }
                }
                Button {
                    schedule.rules.append(ScheduleRule(days: Weekday.weekdays, startMinute: 9 * 60, endMinute: 17 * 60, mode: .alternativeSpeeds))
                } label: {
                    Label(String(localized: "Add Rule"), systemImage: "plus").labelStyle(.titleAndIcon)
                }
                .buttonStyle(.settingsCompact)
            }
        }
    }
}

/// A 7 × 24 preview of the week: alternative-speed hours in green, paused hours dim.
private struct ScheduleWeekGrid: View {
    let schedule: BandwidthSchedule

    private enum Cell: Equatable { case normal, alternative, limited, paused }

    var body: some View {
        let days = Weekday.ordered()
        let now = currentSlot()
        let cells = days.map { day in (0..<24).map { cell(day: day, hour: $0) } }
        let all: [Cell] = cells.flatMap { $0 }
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                Color.clear.frame(width: 34, height: 10)
                ForEach(0..<24, id: \.self) { hour in
                    Text(hour % 6 == 0 ? String(format: "%02d", hour) : " ")
                        .font(Pulse.mono(9))
                        .foregroundStyle(Pulse.text3)
                        .fixedSize()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            ForEach(Array(days.enumerated()), id: \.offset) { row, day in
                HStack(spacing: 2) {
                    Text(day.shortName().uppercased())
                        .font(Pulse.mono(9))
                        .foregroundStyle(Pulse.text3)
                        .lineLimit(1)
                        .frame(width: 34, alignment: .leading)
                    ForEach(0..<24, id: \.self) { hour in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(color(cells[row][hour]))
                            .frame(maxWidth: .infinity)
                            .frame(height: 14)
                            .overlay {
                                if now.day == day && now.hour == hour {
                                    RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Pulse.text, lineWidth: 1.5)
                                }
                            }
                    }
                }
            }
            HStack(spacing: 14) {
                legend(String(localized: "Alternative speeds"), .alternative)
                if all.contains(.limited) { legend(String(localized: "Custom limits"), .limited) }
                legend(String(localized: "Paused"), .paused)
                legend(String(localized: "Normal limits"), .normal)
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).strokeBorder(Pulse.text, lineWidth: 1.2).frame(width: 9, height: 9)
                    Text(String(localized: "Now"))
                }
                .font(Pulse.caption).foregroundStyle(Pulse.text2)
            }
            .padding(.top, 6)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Week preview"))
        .accessibilityValue(Text(summary(days: days, cells: cells)))
    }

    private func legend(_ title: String, _ cell: Cell) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color(cell)).frame(width: 9, height: 9)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Pulse.line2, lineWidth: cell == .normal ? 1 : 0))
            Text(title)
        }
        .font(Pulse.caption)
        .foregroundStyle(Pulse.text2)
    }

    private func color(_ cell: Cell) -> Color {
        switch cell {
        case .alternative: Pulse.green
        case .limited: Pulse.green.opacity(0.45)
        case .paused: Pulse.paused.opacity(0.45)
        case .normal: Pulse.field
        }
    }

    private func rank(_ mode: ScheduleMode) -> Int {
        switch mode {
        case .normal: 0
        case .limited: 1
        case .alternativeSpeeds: 2
        case .paused: 3
        }
    }

    /// The mode in force in the middle of `hour` on `day`, following `BandwidthSchedule.activeMode`.
    private func cell(day: Weekday, hour: Int) -> Cell {
        let minute = hour * 60 + 30
        let yesterday = day.previous
        var best: ScheduleMode?
        for rule in schedule.rules where rule.isEnabled {
            var hit = false
            if rule.startMinute == rule.endMinute {
                hit = rule.days.contains(day)
            } else if rule.startMinute < rule.endMinute {
                hit = rule.days.contains(day) && minute >= rule.startMinute && minute < rule.endMinute
            } else {
                hit = (rule.days.contains(day) && minute >= rule.startMinute) || (rule.days.contains(yesterday) && minute < rule.endMinute)
            }
            if hit, best.map({ rank(rule.mode) > rank($0) }) ?? true { best = rule.mode }
        }
        switch best {
        case .alternativeSpeeds: return .alternative
        case .limited: return .limited
        case .paused: return .paused
        case .normal, .none: return .normal
        }
    }

    private func currentSlot() -> (day: Weekday?, hour: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = schedule.timeZone
        let comps = calendar.dateComponents([.weekday, .hour], from: Date())
        return (comps.weekday.flatMap(Weekday.init(rawValue:)), comps.hour ?? -1)
    }

    private func summary(days: [Weekday], cells: [[Cell]]) -> String {
        let flat: [Cell] = cells.flatMap { $0 }
        var alternative = 0
        var paused = 0
        for cell in flat {
            switch cell {
            case .alternative, .limited: alternative += 1
            case .paused: paused += 1
            case .normal: break
            }
        }
        return String(localized: "\(alternative) hours a week on alternative or custom limits, \(paused) hours paused.")
    }
}

/// One schedule rule: mode, days and a from–until time.
private struct ScheduleRuleEditor: View {
    @Binding var rule: ScheduleRule
    let remove: () -> Void
    @State private var switchHovered = false

    private var modeOptions: [(value: ScheduleMode, title: String)] {
        var options: [(value: ScheduleMode, title: String)] = [
            (.alternativeSpeeds, String(localized: "Alternative")),
            (.paused, String(localized: "Paused")),
            (.normal, String(localized: "Normal")),
        ]
        if case .limited = rule.mode { options.append((rule.mode, String(localized: "Custom"))) }
        return options
    }

    private var daysSummary: String {
        if rule.days.isEmpty { return String(localized: "No days") }
        if rule.days.count == 7 { return String(localized: "Every day") }
        if rule.days == Weekday.weekdays { return String(localized: "Weekdays") }
        if rule.days == Weekday.weekend { return String(localized: "Weekend") }
        return Weekday.ordered().filter { rule.days.contains($0) }.map { $0.shortName() }.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(String(localized: "Rule · \(daysSummary)")).pulseLabelStyle()
                Spacer(minLength: 8)
                Button { rule.isEnabled.toggle() } label: {
                    HStack(spacing: 8) {
                        Text(rule.isEnabled ? String(localized: "On") : String(localized: "Off"))
                            .font(Pulse.caption).foregroundStyle(Pulse.text2)
                        PulseSwitchTrack(isOn: rule.isEnabled, hovered: switchHovered)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { switchHovered = $0 }
                .accessibilityLabel(Text("Rule enabled"))
                .accessibilityAddTraits(.isToggle)
                .accessibilityValue(rule.isEnabled ? Text("On") : Text("Off"))
                Button(action: remove) { Image(systemName: "trash") }
                    .buttonStyle(PulseIconButtonStyle(size: 26, tint: Pulse.red))
                    .accessibilityLabel(Text("Remove rule"))
                    .pulseHelp(String(localized: "Remove this rule"))
            }
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    PulseSegmented(selection: $rule.mode, options: modeOptions, compact: true)
                        .accessibilityLabel(Text("Mode"))
                    WeekdayChips(days: $rule.days)
                }
                Spacer(minLength: 8)
                HStack(alignment: .center, spacing: 10) {
                    TimeOfDayPicker(title: String(localized: "From"), minutes: $rule.startMinute)
                    Text(String(localized: "to")).font(Pulse.small).foregroundStyle(Pulse.text3).padding(.top, 16)
                    TimeOfDayPicker(title: String(localized: "Until"), minutes: $rule.endMinute)
                }
            }
            if rule.endMinute < rule.startMinute {
                SettingsNote(text: String(localized: "Ends the next day."))
            }
        }
        .opacity(rule.isEnabled ? 1 : 0.6)
        .accessibilityElement(children: .contain)
    }
}

/// Round day chips (M T W T F S S) that toggle the rule's days.
private struct WeekdayChips: View {
    @Binding var days: Set<Weekday>

    var body: some View {
        let calendar = Calendar.autoupdatingCurrent
        HStack(spacing: 5) {
            ForEach(Weekday.ordered(calendar: calendar)) { day in
                DayChip(letter: calendar.veryShortWeekdaySymbols[day.rawValue - 1],
                        name: calendar.weekdaySymbols[day.rawValue - 1],
                        selected: days.contains(day)) {
                    if days.contains(day) { days.remove(day) } else { days.insert(day) }
                }
            }
        }
    }
}

private struct DayChip: View {
    let letter: String
    let name: String
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(letter)
                .font(Pulse.font(11, selected ? .medium : .regular))
                .foregroundStyle(selected ? Pulse.background : (hovered ? Pulse.text : Pulse.text2))
                .frame(width: 26, height: 26)
                .background(selected ? Pulse.text : (hovered ? Pulse.hover : .clear), in: Circle())
                .overlay(Circle().strokeBorder(selected ? .clear : Pulse.line2, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: selected)
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// A time of day as two drum columns, hour and minute. Click a neighbour, drag, use the arrow
/// keys or VoiceOver's adjust actions to change it. Minutes move in steps of five.
struct TimeOfDayPicker: View {
    let title: String
    @Binding var minutes: Int

    var body: some View {
        let hour = (minutes / 60) % 24
        let minute = minutes % 60
        VStack(spacing: 4) {
            Text(title).pulseLabelStyle()
            HStack(spacing: 2) {
                TimeDrum(title: String(localized: "\(title) hour"), value: hour, count: 24, step: 1) { minutes = $0 * 60 + minute }
                Text(":").font(Pulse.mono(18, .medium)).foregroundStyle(Pulse.text2).accessibilityHidden(true)
                TimeDrum(title: String(localized: "\(title) minute"), value: minute, count: 60, step: 5) { minutes = hour * 60 + $0 }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct TimeDrum: View {
    let title: String
    let value: Int
    let count: Int
    let step: Int
    let set: (Int) -> Void
    @State private var dragOrigin: Int?
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 2) {
            neighbour(-1)
            LCDText(text: Self.twoDigits(value), size: 22)
                .frame(width: 50, height: 32)
                .background(Pulse.field, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(focused ? Pulse.green : (hovered ? Pulse.line2 : Pulse.fieldLine), lineWidth: focused ? 1.5 : 1)
                }
            neighbour(1)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { drag in
                let origin = dragOrigin ?? value
                if dragOrigin == nil { dragOrigin = origin }
                let steps = Int((-drag.translation.height / 14).rounded())
                let target = moved(origin, by: steps)
                if target != value { set(target) }
            }
            .onEnded { _ in dragOrigin = nil })
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.upArrow) { set(moved(value, by: 1)); return .handled }
        .onKeyPress(.downArrow) { set(moved(value, by: -1)); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(Self.twoDigits(value)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(moved(value, by: 1))
            case .decrement: set(moved(value, by: -1))
            @unknown default: break
            }
        }
    }

    private func neighbour(_ offset: Int) -> some View {
        let target = moved(value, by: offset)
        return NeighbourDigit(text: Self.twoDigits(target)) { set(target) }
    }

    /// Moves `steps` steps from `start`, snapping to the step grid and wrapping around.
    private func moved(_ start: Int, by steps: Int) -> Int {
        var current = start
        if steps > 0 {
            for _ in 0..<steps { current = ((current / step) + 1) * step }
        } else if steps < 0 {
            for _ in 0..<(-steps) { current = current % step == 0 ? current - step : (current / step) * step }
        }
        return ((current % count) + count) % count
    }

    static func twoDigits(_ value: Int) -> String { String(format: "%02d", value) }
}

private struct NeighbourDigit: View {
    let text: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Text(text)
            .font(Pulse.mono(11))
            .foregroundStyle(hovered ? Pulse.text : Pulse.text3)
            .frame(width: 50, height: 16)
            .background(hovered ? Pulse.hover : .clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .onHover { hovered = $0 }
    }
}

// MARK: - Queue

struct QueueSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        SettingsPage {
            SettingsGroup(title: String(localized: "Active torrents"),
                          footer: String(localized: "Force-started torrents always run, regardless of these limits.")) {
                SettingsStepperRow(title: String(localized: "Downloads at once"), value: $app.settings.engine.maxActiveDownloads, range: 1...100)
                SettingsStepperRow(title: String(localized: "Seeds at once"), value: $app.settings.engine.maxActiveSeeds, range: 0...500)
                SettingsStepperRow(title: String(localized: "Total active"), value: $app.settings.engine.maxActiveTorrents, range: 1...1000)
                SettingsSwitch(String(localized: "Don’t count slow torrents toward these limits"),
                               hint: String(localized: "Lets queued torrents start when active ones barely move."),
                               isOn: $app.settings.engine.dontCountSlowTorrents)
            }
            SettingsGroup(title: String(localized: "Seeding limits")) {
                SeedingLimitsEditor(limits: $app.settings.seedingLimits)
            }
            SettingsGroup(title: String(localized: "Stalled downloads"),
                          footer: String(localized: "Stalled torrents appear under Stalled in the sidebar.")) {
                SettingsStepperRow(title: String(localized: "Mark stalled after"),
                                   value: Binding(get: { Int(app.settings.stallPolicy.threshold / 60) },
                                                  set: { app.settings.stallPolicy.threshold = TimeInterval(max(1, $0) * 60) }),
                                   range: 1...240, format: { String(localized: "\($0) min") })
                SpeedLimitField(title: String(localized: "When slower than"), bytesPerSecond: Binding(
                    get: { Int(app.settings.stallPolicy.minimumRate) }, set: { app.settings.stallPolicy.minimumRate = Int64($0) }))
            }
            SettingsGroup(title: String(localized: "Disk space")) {
                SettingsSwitch(String(localized: "Pause downloads when disk space runs low"), isOn: $app.settings.diskPressure.isEnabled)
                SettingsStepperRow(title: String(localized: "Keep free"),
                                   value: Binding(get: { Int(app.settings.diskPressure.minimumFreeBytes / 1_073_741_824) },
                                                  set: { app.settings.diskPressure.minimumFreeBytes = Int64(max(1, $0)) * 1_073_741_824 }),
                                   range: 1...500, format: { "\($0) GB" })
                    .disabled(!app.settings.diskPressure.isEnabled)
                    .opacity(app.settings.diskPressure.isEnabled ? 1 : 0.5)
            }
        }
    }
}

// MARK: - Network

struct NetworkSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var proxyPassword = ""
    @State private var portText = ""

    var body: some View {
        @Bindable var app = app
        let problems = app.settings.engine.validationProblems()
        SettingsPage {
            if !problems.isEmpty {
                SettingsGroup {
                    ForEach(problems, id: \.self) { SettingsWarning(text: $0) }
                }
            }
            SettingsGroup(title: String(localized: "Listening")) {
                SettingsRow(title: String(localized: "Incoming port"), hint: String(localized: "Peers connect to you on this port.")) {
                    HStack(spacing: 8) {
                        SettingsField(prompt: String(localized: "Port"), text: $portText, monospaced: true,
                                      identifier: "settings.port", onSubmit: applyPort)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 84)
                        Button(String(localized: "Random")) {
                            var g = SystemRandomNumberGenerator()
                            app.settings.chosenListenPort = EngineConfiguration.randomPort(using: &g)
                            portText = "\(app.settings.chosenListenPort)"
                        }
                        .buttonStyle(.settingsCompact)
                        Button(String(localized: "Test…")) { openWindow(id: WindowID.networkHealth) }
                            .buttonStyle(.settingsCompact)
                    }
                }
                SettingsSwitch(String(localized: "Pick a new random port at each launch"), isOn: $app.settings.engine.randomizePortOnLaunch)
                SettingsRow(title: String(localized: "Address announced to trackers"),
                            hint: String(localized: "For VPN or server setups. Leave empty to let trackers see your address.")) {
                    SettingsField(prompt: String(localized: "Automatic"),
                                  text: Binding(get: { app.settings.engine.announceIP ?? "" },
                                                set: { app.settings.engine.announceIP = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }),
                                  monospaced: true, identifier: "settings.announceIP")
                        .frame(width: 200)
                }
                SettingsSwitch("UPnP", hint: String(localized: "Asks your router to forward the port. Uses the local network."),
                               isOn: $app.settings.engine.enableUPnP)
                SettingsSwitch("NAT-PMP", isOn: $app.settings.engine.enableNATPMP)
            }
            SettingsGroup(title: String(localized: "Protocols")) {
                SettingsSwitch("TCP", isOn: $app.settings.engine.enableTCP)
                SettingsSwitch("µTP", hint: String(localized: "Congestion-friendly transport that yields to other traffic."),
                               isOn: $app.settings.engine.enableUTP)
                SettingsSwitch("IPv4", isOn: $app.settings.engine.enableIPv4)
                SettingsSwitch("IPv6", isOn: $app.settings.engine.enableIPv6)
            }
            SettingsGroup(title: String(localized: "Peer discovery")) {
                SettingsSwitch(String(localized: "Distributed Hash Table (DHT)"),
                               hint: String(localized: "Finds peers without trackers. Off automatically for private torrents."),
                               isOn: $app.settings.engine.enableDHT)
                SettingsSwitch(String(localized: "Peer Exchange (PEX)"), isOn: $app.settings.engine.enablePEX)
                SettingsSwitch(String(localized: "Local Peer Discovery"),
                               hint: String(localized: "Finds peers on this network; macOS may ask for Local Network access."),
                               isOn: $app.settings.engine.enableLSD)
            }
            SettingsGroup(title: String(localized: "Encryption")) {
                SettingsRow(title: String(localized: "Encryption"),
                            hint: String(localized: "Gets past simple traffic shaping. It doesn’t hide what you download from peers or make you anonymous.")) {
                    PulsePicker(title: String(localized: "Encryption"), selection: $app.settings.engine.encryption,
                                options: EncryptionPolicy.allCases.map { (value: $0, title: $0.title) }, width: 240)
                }
            }
            SettingsGroup(title: String(localized: "Connections")) {
                SettingsStepperRow(title: String(localized: "Maximum connections"), value: $app.settings.engine.maxConnections, range: 20...5000, step: 20)
                SettingsStepperRow(title: String(localized: "Per torrent"), value: $app.settings.engine.maxConnectionsPerTorrent, range: 5...1000, step: 5)
                SettingsStepperRow(title: String(localized: "Upload slots"), value: $app.settings.engine.uploadSlots, range: 1...500)
                SettingsStepperRow(title: String(localized: "Upload slots per torrent"), value: $app.settings.engine.uploadSlotsPerTorrent, range: 1...100)
            }
            SettingsGroup(title: String(localized: "Proxy"),
                          footer: String(localized: "A proxy changes the path your traffic takes. It doesn’t make you anonymous, and peers still see what you share.")) {
                SettingsRow(title: String(localized: "Proxy")) {
                    PulseSegmented(selection: $app.settings.engine.proxy.kind,
                                   options: ProxyKind.allCases.map { (value: $0, title: $0.title) }, compact: true)
                        .accessibilityLabel(Text("Proxy"))
                }
                if app.settings.engine.proxy.kind != .none {
                    SettingsRow(title: String(localized: "Host")) {
                        SettingsField(prompt: String(localized: "Host"), text: $app.settings.engine.proxy.host, monospaced: true)
                            .frame(width: 240)
                    }
                    SettingsRow(title: String(localized: "Port")) {
                        SettingsNumberField(prompt: String(localized: "Port"), value: $app.settings.engine.proxy.port)
                    }
                    SettingsSwitch(String(localized: "Requires authentication"), isOn: $app.settings.engine.proxy.usesAuthentication)
                    if app.settings.engine.proxy.usesAuthentication {
                        SettingsRow(title: String(localized: "Username")) {
                            SettingsField(prompt: String(localized: "Username"), text: $app.settings.engine.proxy.username)
                                .frame(width: 240)
                        }
                        SettingsRow(title: String(localized: "Password"), hint: String(localized: "Stored in the Keychain. Press Return to save.")) {
                            SettingsField(prompt: String(localized: "Password"), text: $proxyPassword, secure: true) {
                                try? app.secrets.set(Data(proxyPassword.utf8), for: "proxy-password")
                                app.applyEngineConfiguration()
                            }
                            .frame(width: 240)
                        }
                    }
                    SettingsSwitch(String(localized: "Use for peer connections"), isOn: $app.settings.engine.proxy.proxyPeerConnections)
                    SettingsSwitch(String(localized: "Use for trackers"), isOn: $app.settings.engine.proxy.proxyTrackerConnections)
                    SettingsSwitch(String(localized: "Resolve host names through the proxy"), isOn: $app.settings.engine.proxy.resolveHostnamesThroughProxy)
                }
            }
            SettingsGroup(title: String(localized: "Interface binding"),
                          footer: String(localized: "Binding to a VPN interface keeps BitTorrent traffic on it. Whether that protects your privacy depends on the VPN provider.")) {
                SettingsRow(title: String(localized: "Network interface")) {
                    PulsePicker(title: String(localized: "Network interface"),
                                selection: Binding(get: { app.settings.engine.bindInterface ?? "" },
                                                   set: { app.settings.engine.bindInterface = $0.isEmpty ? nil : $0 }),
                                options: interfaceOptions, width: 260)
                }
                SettingsSwitch(String(localized: "VPN-only mode"),
                               hint: String(localized: "Pauses all transfers when the chosen interface disappears, and resumes when it returns."),
                               isOn: $app.settings.engine.vpnOnlyMode)
                    .disabled(app.settings.engine.bindInterface == nil)
            }
        }
        .onAppear { portText = "\(app.settings.chosenListenPort)" }
    }

    private var interfaceOptions: [(value: String, title: String)] {
        [(value: "", title: String(localized: "Any"))] + NetworkDiagnostics.interfaces().filter { !$0.isLoopback }.map { interface in
            let vpn = interface.looksLikeVPN ? String(localized: " (VPN?)") : ""
            return (value: interface.name, title: "\(interface.name)\(vpn) \(interface.addresses.first ?? "")")
        }
    }

    private func applyPort() {
        if let port = Int(portText), (1024...65535).contains(port) { app.settings.chosenListenPort = port }
        portText = "\(app.settings.chosenListenPort)"
    }
}

// MARK: - Privacy

struct PrivacySettings: View {
    @Environment(AppModel.self) private var app
    @State private var trackersText = ""

    var body: some View {
        @Bindable var app = app
        SettingsPage {
            SettingsGroup(title: String(localized: "Security Center"), footer: SecurityReport.disclaimer) {
                SettingsSwitch(String(localized: "Inspect torrents for risky content before adding"), isOn: $app.settings.inspectBeforeAdding)
                SettingsSwitch(String(localized: "Label downloaded files with their origin for Gatekeeper"),
                               hint: String(localized: "Files keep macOS quarantine, so apps are checked before they first open."),
                               isOn: $app.settings.quarantineDownloads)
            }
            SettingsGroup {
                SettingsSwitch(String(localized: "Reduce identifying information"),
                               hint: String(localized: "Hides the client name and version from peers and trackers. Some private trackers reject this. It doesn’t make you anonymous."),
                               isOn: $app.settings.engine.anonymousMode)
            }
            SettingsGroup(title: String(localized: "Default trackers"),
                          footer: String(localized: "Added to new public torrents (never to private ones). One URL per line.")) {
                SettingsTextArea(label: String(localized: "Default trackers"), text: $trackersText)
                    .onChange(of: trackersText) { _, text in
                        let parsed = text.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }
                            .filter { ["http", "https", "udp", "ws", "wss"].contains(URL(string: $0)?.scheme?.lowercased() ?? "") }
                        if parsed != app.settings.engine.defaultTrackers { app.settings.engine.defaultTrackers = parsed }
                    }
                    // Restore Defaults (or any change made elsewhere) shows up here, instead of the
                    // old text being written back on the next keystroke.
                    .onChange(of: app.settings.engine.defaultTrackers) { _, trackers in
                        let current = trackersText.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                        if current != trackers { trackersText = trackers.joined(separator: "\n") }
                    }
            }
            SettingsGroup(title: String(localized: "IP blocklist"),
                          footer: String(localized: "Blocks connections to listed addresses. Lists are parsed in a streaming fashion and never executed.")) {
                SettingsSwitch(String(localized: "Use an IP blocklist"), isOn: $app.settings.blocklist.isEnabled)
                SettingsRow(title: String(localized: "List URL"), hint: String(localized: "HTTPS only.")) {
                    SettingsField(prompt: "https://", text: $app.settings.blocklist.urlString, monospaced: true)
                        .frame(width: 280)
                }
                SettingsRow(title: String(localized: "Update automatically"), hint: String(localized: "Downloads the list again from its URL.")) {
                    PulsePicker(title: String(localized: "Update automatically"), selection: $app.settings.blocklist.autoUpdateDays,
                                options: [(value: 0, title: String(localized: "Never")), (value: 1, title: String(localized: "Every day")),
                                          (value: 7, title: String(localized: "Every week")), (value: 30, title: String(localized: "Every month"))])
                }
                HStack(spacing: 8) {
                    Button(String(localized: "Update Now")) { Task { await app.automation.reloadBlocklist(download: true) } }
                        .buttonStyle(.settingsCompact)
                        .disabled(!app.settings.blocklist.isEnabled || app.settings.blocklist.urlString.isEmpty)
                    Button(String(localized: "Load File…")) {
                        if let url = OpenPanels.chooseFileOrFolder(message: String(localized: "Choose a P2P, DAT or CIDR blocklist (optionally gzip-compressed)")) {
                            Task {
                                if let record = try? await app.bookmarks.remember(url, role: .other, key: "blocklist-file") {
                                    app.settings.blocklist.fileBookmark = record.id
                                    await app.automation.reloadBlocklist(download: false)
                                }
                            }
                        }
                    }
                    .buttonStyle(.settingsCompact)
                    Spacer(minLength: 8)
                    if let error = app.settings.blocklist.lastError {
                        SettingsWarning(text: error)
                    } else if let date = app.settings.blocklist.lastUpdated {
                        Text(String(localized: "\(TransferFormat.count(app.settings.blocklist.ruleCount)) rules, updated \(TransferFormat.relative(date))"))
                            .font(Pulse.small).foregroundStyle(Pulse.text2)
                    }
                }
            }
        }
        .onAppear { trackersText = app.settings.engine.defaultTrackers.joined(separator: "\n") }
    }
}

// MARK: - Notifications

struct NotificationSettings: View {
    @Environment(AppModel.self) private var app
    @State private var denied = false
    var body: some View {
        SettingsPage {
            SettingsGroup(footer: String(localized: "macOS asks for permission the first time you turn one of these on.")) {
                SettingsSwitch(String(localized: "When a download completes"), isOn: binding(\.notifyOnCompletion))
                SettingsSwitch(String(localized: "When a torrent stops with an error"), isOn: binding(\.notifyOnError))
                SettingsSwitch(String(localized: "When an RSS rule adds a torrent"), isOn: binding(\.notifyOnRSSDownload))
                SettingsSwitch(String(localized: "When a torrent finishes seeding"), isOn: binding(\.notifyOnSeedingFinished))
                SettingsSwitch(String(localized: "When a torrent is added from the watched folder"), isOn: binding(\.notifyOnWatchedFolderAdd))
                SettingsSwitch(String(localized: "When the bandwidth schedule changes speeds"), isOn: binding(\.notifyOnScheduleChange))
            }
            SettingsGroup(title: String(localized: "Sounds"),
                          footer: String(localized: "Sounds play even when notifications are off.")) {
                SettingsRow(title: String(localized: "When a download finishes")) {
                    PulsePicker(title: String(localized: "Download sound"), selection: soundBinding(\.downloadFinishedSound), options: soundOptions)
                }
                SettingsRow(title: String(localized: "When seeding finishes")) {
                    PulsePicker(title: String(localized: "Seeding sound"), selection: soundBinding(\.seedingFinishedSound), options: soundOptions)
                }
            }
            if denied || app.notifications.authorization == .denied {
                SettingsGroup {
                    SettingsRow(title: String(localized: "Notifications are off for Torrentia in System Settings.")) {
                        Button(String(localized: "Open Notification Settings")) { app.notifications.openSystemNotificationSettings() }
                            .buttonStyle(.settingsCompact)
                    }
                }
            }
        }
        .task { await app.notifications.refreshAuthorization() }
    }

    private var soundOptions: [(value: String?, title: String)] {
        [(value: String?.none, title: String(localized: "None"))] + NotificationController.systemSounds.map { (value: String?.some($0), title: $0) }
    }

    /// Choosing a sound plays it once, so the user hears what they picked.
    private func soundBinding(_ key: WritableKeyPath<AppSettings, String?>) -> Binding<String?> {
        Binding { app.settings[keyPath: key] } set: { name in
            app.settings[keyPath: key] = name
            app.notifications.play(sound: name)
        }
    }

    private func binding(_ key: WritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding {
            app.settings[keyPath: key]
        } set: { on in
            app.settings[keyPath: key] = on
            guard on else { return }
            Task {
                let granted = await app.notifications.requestAuthorizationIfNeeded()
                denied = !granted
                if !granted { app.settings[keyPath: key] = false }
            }
        }
    }
}

// MARK: - Updates

struct UpdateSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        SettingsPage {
            SettingsGroup(title: String(localized: "Version")) {
                SettingsRow(title: "Torrentia") {
                    SettingsValue(text: app.version.marketing, monospaced: true)
                        .accessibilityIdentifier("settings.version")
                }
                SettingsRow(title: String(localized: "Engine")) {
                    SettingsValue(text: TorrentiaEngineInfo.version, monospaced: true)
                }
            }
            SettingsGroup(title: String(localized: "Updates"),
                          footer: String(localized: "Updates are verified with an EdDSA signature and Apple’s Developer ID checks before they install.")) {
                SettingsSwitch(String(localized: "Check for updates automatically"), isOn: $app.settings.automaticallyCheckForUpdates)
                SettingsRow(title: String(localized: "Channel")) {
                    PulseSegmented(selection: $app.settings.updateChannel,
                                   options: AppSettings.UpdateChannel.allCases.map { (value: $0, title: $0.title) })
                        .accessibilityLabel(Text("Channel"))
                }
                HStack(spacing: 12) {
                    Button(String(localized: "Check Now")) { app.updates.checkForUpdates() }
                        .buttonStyle(.settingsCompact)
                        .disabled(!app.updates.canCheck)
                    switch app.updates.status {
                    case .notConfigured(let reason):
                        SettingsWarning(text: reason, symbol: "info.circle", tint: Pulse.text3)
                    case .failed(let message):
                        SettingsWarning(text: message)
                    case .checking:
                        Text(String(localized: "Checking…")).font(Pulse.small).foregroundStyle(Pulse.text2)
                    case .idle:
                        if let last = app.updates.lastCheck {
                            Text(String(localized: "Last checked \(TransferFormat.relative(last))")).font(Pulse.small).foregroundStyle(Pulse.text2)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: - Advanced

struct AdvancedSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        SettingsPage {
            SettingsGroup(title: String(localized: "Disk and memory"),
                          footer: String(localized: "Defaults are conservative for 8 GB Macs. The disk access mode takes effect after relaunching.")) {
                SettingsRow(title: String(localized: "Disk access")) {
                    PulsePicker(title: String(localized: "Disk access"), selection: $app.settings.engine.diskBackend,
                                options: DiskBackend.allCases.map { (value: $0, title: $0.title) }, width: 290)
                }
                SettingsStepperRow(title: String(localized: "Write buffer"), value: $app.settings.engine.maxQueuedDiskMiB,
                                   range: 4...512, step: 4, format: { "\($0) MB" })
                SettingsStepperRow(title: String(localized: "Disk threads"), value: $app.settings.engine.diskThreads, range: 1...16)
                SettingsStepperRow(title: String(localized: "Hashing threads"), value: $app.settings.engine.hashingThreads, range: 1...8)
            }
            SettingsGroup(title: String(localized: "Power and heat")) {
                SettingsRow(title: String(localized: "On battery")) {
                    PulsePicker(title: String(localized: "On battery"), selection: $app.settings.batteryPolicy,
                                options: AppSettings.BatteryPolicy.allCases.map { (value: $0, title: $0.title) }, width: 270)
                }
                SettingsSwitch(String(localized: "Reduce background work in Low Power Mode"), isOn: $app.settings.respondToLowPowerMode)
                SettingsSwitch(String(localized: "Reduce hashing under heavy thermal pressure"), isOn: $app.settings.respondToThermalPressure)
            }
            SettingsGroup(title: "DHT") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(localized: "Bootstrap nodes")).font(Pulse.body).foregroundStyle(Pulse.text)
                    PulseFieldBox {
                        TextField(String(localized: "Bootstrap nodes"), text: $app.settings.engine.dhtBootstrapNodes, axis: .vertical)
                            .font(Pulse.mono(12))
                            .foregroundStyle(Pulse.text)
                            .lineLimit(2...6)
                    }
                }
            }
            SettingsGroup(title: String(localized: "Diagnostics"),
                          footer: String(localized: "Diagnostics are redacted: tracker passkeys, tokens, home-folder paths and parts of IP addresses are removed.")) {
                HStack(spacing: 8) {
                    Button(String(localized: "Export Diagnostics…")) { Diagnostics.export(app) }
                        .buttonStyle(.settingsCompact)
                    Button(String(localized: "Show Logs Folder")) { NSWorkspace.shared.activateFileViewerSelecting([app.environment.logsDirectory]) }
                        .buttonStyle(.settingsCompact)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: - About

struct AboutSettings: View {
    @Environment(AppModel.self) private var app
    @State private var notices = ""

    var body: some View {
        SettingsPage {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Torrentia").font(Pulse.font(24, .medium, relativeTo: .title)).foregroundStyle(Pulse.text)
                    Text(String(localized: "Version \(app.version.marketing)")).font(Pulse.body).foregroundStyle(Pulse.text2)
                        .accessibilityIdentifier("about.version")
                    Text("\(TorrentiaEngineInfo.version) · \(String(AppVersion.engineCommit.prefix(12)))")
                        .font(Pulse.mono(11)).foregroundStyle(Pulse.text3)
                }
                Spacer(minLength: 0)
            }
            .pulseCard(radius: 12, padding: 18)
            Text(String(localized: "Torrentia is free software under the BSD 3-Clause License. It contains no advertising, analytics or tracking."))
                .font(Pulse.body).foregroundStyle(Pulse.text2)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Third-party notices")).pulseLabelStyle().padding(.leading, 4).accessibilityAddTraits(.isHeader)
                Text(notices.isEmpty ? String(localized: "Notices unavailable.") : notices)
                    .font(Pulse.mono(11))
                    .foregroundStyle(Pulse.text2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pulseCard(radius: 12, padding: 14)
            }
        }
        .task {
            if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") {
                notices = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            }
        }
    }
}


// MARK: - Default app

/// Shows whether Torrentia opens magnet links and .torrent files, with a button to make it so.
struct DefaultAppGroup: View {
    @State private var isDefault = DefaultApp.isDefault()
    @State private var error: String?

    var body: some View {
        SettingsGroup(title: String(localized: "Default app")) {
            SettingsRow(title: isDefault ? String(localized: "Torrentia opens magnet links and .torrent files.")
                                         : String(localized: "Another app opens magnet links or .torrent files.")) {
                if !isDefault {
                    Button(String(localized: "Make Torrentia the Default")) {
                        Task {
                            error = await DefaultApp.makeDefault()
                            isDefault = DefaultApp.isDefault()
                        }
                    }
                    .buttonStyle(.settingsCompact)
                }
            }
            if let error { SettingsWarning(text: error) }
        }
        .onAppear { isDefault = DefaultApp.isDefault() }
    }
}

enum DefaultApp {
    static let torrentType = UTType("org.bittorrent.torrent") ?? .data

    static func isDefault() -> Bool {
        let me = Bundle.main.bundleURL.standardizedFileURL
        let magnet = URL(string: "magnet:?xt=urn:btih:0").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        let torrent = NSWorkspace.shared.urlForApplication(toOpen: torrentType)
        return magnet?.standardizedFileURL == me && torrent?.standardizedFileURL == me
    }

    /// Returns an error message, or nil when both handlers were set. macOS may ask the user
    /// to confirm the change.
    static func makeDefault() async -> String? {
        let me = Bundle.main.bundleURL
        do {
            try await NSWorkspace.shared.setDefaultApplication(at: me, toOpenURLsWithScheme: "magnet")
            try await NSWorkspace.shared.setDefaultApplication(at: me, toOpen: torrentType)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
