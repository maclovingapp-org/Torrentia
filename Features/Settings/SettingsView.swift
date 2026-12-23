import AppKit
import SwiftUI

/// Settings with a searchable sidebar. Each section offers its own Restore Defaults; there
/// is deliberately no global reset.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var selection: SettingsSection? = QAAutomation.requestedSettingsSection ?? .general
    @State private var search = ""
    @State private var confirmRestore: SettingsSection?

    private var sections: [SettingsSection] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return SettingsSection.allCases }
        return SettingsSection.allCases.filter { section in
            section.title.lowercased().contains(query) || section.keywords.contains { $0.contains(query) }
        }
    }

    var body: some View {
        let restoring = confirmRestore
        HStack(spacing: 0) {
            sidebar
                .frame(width: 214)
                .frame(maxHeight: .infinity)
                .background(Pulse.card.opacity(0.55))
                .overlay(alignment: .trailing) { Rectangle().fill(Pulse.line).frame(width: 1) }
            detail
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .background(SettingsWindowStyler())
        // No stock title or toolbar strip above the Pulse content.
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .frame(minWidth: 760, idealWidth: 820, minHeight: 540, idealHeight: 620)
        .pulseConfirm(restoring.map { String(localized: "Restore \($0.title) settings to their defaults?") } ?? "",
                      isPresented: Binding(get: { confirmRestore != nil }, set: { if !$0 { confirmRestore = nil } }),
                      message: String(localized: "Only this section changes. Your torrents, labels and other settings are kept."),
                      actions: [
                        PulseConfirmAction(title: String(localized: "Cancel"), role: .cancel),
                        PulseConfirmAction(title: String(localized: "Restore Defaults"), role: .primary) {
                            restoring?.restoreDefaults(in: &app.settings)
                        },
                      ])
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settingsWindow")
        .onReceive(NotificationCenter.default.publisher(for: .qaSettingsSection)) { note in
            if let raw = note.object as? String, let section = SettingsSection(rawValue: raw) { selection = section }
        }
        .onChange(of: search) { _, _ in
            if let first = sections.first, selection.map({ !sections.contains($0) }) ?? true { selection = first }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            PulseTextField(prompt: String(localized: "Search settings"), text: $search, icon: "magnifyingglass", clearOnEscape: true)
                .accessibilityLabel(Text("Search settings"))
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        PulseSidebarRow(title: section.title, symbol: section.symbolName, selected: selection == section) {
                            selection = section
                        }
                        .accessibilityIdentifier("settings.section.\(section.rawValue)")
                    }
                    if sections.isEmpty {
                        Text(String(localized: "Nothing matches “\(search)”."))
                            .font(Pulse.caption)
                            .foregroundStyle(Pulse.text3)
                            .padding(.horizontal, 8)
                            .padding(.top, 6)
                    }
                }
            }
            .scrollIndicators(.never)
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(by: 1) }
            .onKeyPress(.upArrow) { move(by: -1) }
        }
        .padding(.horizontal, 12)
        .padding(.top, WindowMetrics.trafficLightsInset)
        .padding(.bottom, 12)
    }

    private func move(by offset: Int) -> KeyPress.Result {
        guard !sections.isEmpty else { return .ignored }
        let index = selection.flatMap { sections.firstIndex(of: $0) } ?? -1
        selection = sections[min(sections.count - 1, max(0, index + offset))]
        return .handled
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let section = selection, sections.contains(section) || search.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    Text(section.title)
                        .font(Pulse.font(22, .regular, relativeTo: .title))
                        .foregroundStyle(Pulse.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 12)
                    if section != .about {
                        Button(String(localized: "Restore Defaults…")) { confirmRestore = section }
                            .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                            .pulseHelp(String(localized: "Restore defaults for \(section.title) only"))
                            .accessibilityIdentifier("settings.restoreDefaults")
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 22)
                .padding(.bottom, 14)
                ScrollView {
                    SettingsSectionView(section: section)
                        .frame(maxWidth: 640, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 28)
                        .padding(.top, 4)
                        .padding(.bottom, 28)
                }
                .scrollIndicators(.automatic)
                .id(section)
            }
        } else {
            PulseEmptyState(title: String(localized: "No Matching Settings"),
                            message: String(localized: "Try another word, such as port, schedule or password."),
                            symbol: "magnifyingglass") { EmptyView() }
        }
    }
}

struct SettingsSectionView: View {
    let section: SettingsSection

    var body: some View {
        switch section {
        case .general: GeneralSettings()
        case .downloads: DownloadSettings()
        case .bandwidth: BandwidthSettings()
        case .queue: QueueSettings()
        case .network: NetworkSettings()
        case .privacy: PrivacySettings()
        case .remote: RemoteSettings()
        case .automation: AutomationSettings()
        case .notifications: NotificationSettings()
        case .updates: UpdateSettings()
        case .advanced: AdvancedSettings()
        case .about: AboutSettings()
        }
    }
}

/// Lets the Settings content run under a transparent title bar, so the sidebar can start below
/// the window buttons the way Torrentia's other windows do.
private struct SettingsWindowStyler: NSViewRepresentable {
    func makeNSView(context: Context) -> StylerView { StylerView() }
    func updateNSView(_ view: StylerView, context: Context) { view.apply() }

    final class StylerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarSeparatorStyle = .none
            window.toolbar?.showsBaselineSeparator = false
            window.backgroundColor = .clear
            window.isMovableByWindowBackground = false
        }
    }
}

// MARK: - Settings building blocks

/// The column of groups that makes up one section.
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 22) { content }
    }
}

/// A titled group of rows with an optional explanation under it.
struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PulseGroup(title: title) { content }
            if let footer {
                Text(footer)
                    .font(Pulse.caption)
                    .foregroundStyle(Pulse.text3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// `PulseRow`'s look, but the trailing controls stay separate accessibility elements, so
/// buttons, fields and their identifiers stay reachable for VoiceOver and UI tests.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var hint: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Pulse.body).foregroundStyle(Pulse.text)
                if let hint {
                    Text(hint).font(Pulse.caption).foregroundStyle(Pulse.text3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            trailing
        }
        .accessibilityElement(children: .contain)
    }
}

/// A switch row: the title (and a one-line hint) leading, the Pulse switch trailing.
struct SettingsSwitch: View {
    let title: String
    var hint: String? = nil
    @Binding var isOn: Bool

    init(_ title: String, hint: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.hint = hint
        self._isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
            if let hint {
                Text(hint).font(Pulse.caption).foregroundStyle(Pulse.text3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.pulse)
    }
}

/// A stepper row with the same range, step and unit as before.
struct SettingsStepperRow: View {
    let title: String
    var hint: String? = nil
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step: Int = 1
    var format: (Int) -> String = { "\($0)" }

    var body: some View {
        SettingsRow(title: title, hint: hint) {
            PulseStepper(title: title, value: $value, range: range, step: step, format: format)
        }
    }
}

/// A read-only value on the trailing edge of a row.
struct SettingsValue: View {
    let text: String
    var monospaced = false
    var body: some View {
        Text(text)
            .font(monospaced ? Pulse.mono(12) : Pulse.small)
            .foregroundStyle(Pulse.text2)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
    }
}

/// An amber warning line with a symbol, so the colour is never the only signal.
struct SettingsWarning: View {
    let text: String
    var symbol = "exclamationmark.triangle.fill"
    var tint = Pulse.amber

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text).font(Pulse.small).foregroundStyle(Pulse.text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A short explanation line inside a group.
struct SettingsNote: View {
    let text: String
    var body: some View {
        Text(text).font(Pulse.caption).foregroundStyle(Pulse.text3).fixedSize(horizontal: false, vertical: true)
    }
}

/// A single-line field in the Pulse field look whose `TextField` keeps an identifier.
struct SettingsField: View {
    let prompt: String
    @Binding var text: String
    var monospaced = false
    var secure = false
    var identifier: String? = nil
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if secure {
                SecureField(prompt, text: $text)
            } else {
                TextField(prompt, text: $text)
            }
        }
        .textFieldStyle(.plain)
        .font(monospaced ? Pulse.mono(12) : Pulse.body)
        .foregroundStyle(Pulse.text)
        .focused($focused)
        .onSubmit(onSubmit)
        .accessibilityLabel(Text(prompt))
        .modifier(OptionalIdentifier(identifier: identifier))
        .padding(.horizontal, 12)
        .frame(minHeight: 30)
        .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous)
                .strokeBorder(focused ? Pulse.green : Pulse.fieldLine, lineWidth: focused ? 1.5 : 1)
        }
        .animation(.easeOut(duration: 0.12), value: focused)
    }
}

private struct OptionalIdentifier: ViewModifier {
    let identifier: String?
    func body(content: Content) -> some View {
        if let identifier { content.accessibilityIdentifier(identifier) } else { content }
    }
}

extension ButtonStyle where Self == PulseButtonStyle {
    /// The compact secondary button used inside settings rows.
    static var settingsCompact: PulseButtonStyle { PulseButtonStyle(kind: .secondary, compact: true) }
}

/// A multi-line text area in the Pulse field look.
struct SettingsTextArea: View {
    let label: String
    @Binding var text: String
    var minHeight: CGFloat = 80
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .font(Pulse.mono(12))
            .foregroundStyle(Pulse.text)
            .scrollContentBackground(.hidden)
            .writingToolsBehavior(.disabled)
            .autocorrectionDisabled()
            .focused($focused)
            .frame(minHeight: minHeight)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous)
                    .strokeBorder(focused ? Pulse.green : Pulse.fieldLine, lineWidth: focused ? 1.5 : 1)
            }
            .accessibilityLabel(Text(label))
    }
}

/// A whole-number field in the Pulse field look.
struct SettingsNumberField: View {
    let prompt: String
    @Binding var value: Int
    var width: CGFloat = 80
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, value: $value, format: .number.grouping(.never))
            .textFieldStyle(.plain)
            .labelsHidden()
            .font(Pulse.mono(12.5))
            .multilineTextAlignment(.trailing)
            .focused($focused)
            .accessibilityLabel(Text(prompt))
            .padding(.horizontal, 10)
            .frame(width: width, height: 30)
            .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous)
                    .strokeBorder(focused ? Pulse.green : Pulse.fieldLine, lineWidth: focused ? 1.5 : 1)
            }
    }
}
