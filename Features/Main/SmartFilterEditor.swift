import SwiftUI
import TorrentiaDomain

struct SmartFilterEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.pulseDismiss) private var dismiss
    @State var filter: SmartFilter
    let onSave: (SmartFilter) -> Void
    private let initialName: String

    init(filter: SmartFilter, onSave: @escaping (SmartFilter) -> Void) {
        _filter = State(initialValue: filter)
        self.onSave = onSave
        initialName = filter.name
    }

    var body: some View {
        let matches = app.store.rows.values.filter { filter.matches(app.store.context(for: $0)) }.count
        PulseModalCard(width: 640) {
            VStack(alignment: .leading, spacing: 16) {
                PulseModalHeader(title: isNew ? String(localized: "New smart filter") : String(localized: "Edit smart filter"),
                                 subtitle: String(localized: "Torrents that match these conditions appear under the filter."))
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "Name")).pulseLabelStyle()
                    PulseTextField(prompt: String(localized: "For example, Large downloads"), text: $filter.name)
                        .accessibilityLabel(Text("Name"))
                }
                HStack(spacing: 10) {
                    Text(String(localized: "Match")).pulseLabelStyle()
                    PulseSegmented(selection: $filter.conjunction, options: [
                        (SmartFilter.Conjunction.all, String(localized: "All conditions")),
                        (SmartFilter.Conjunction.any, String(localized: "Any condition")),
                    ])
                    .accessibilityLabel(Text("Match"))
                }
                VStack(spacing: 8) {
                    ForEach($filter.conditions) { $condition in
                        HStack(spacing: 8) {
                            PulsePicker(title: String(localized: "Field"), selection: $condition.field,
                                        options: SmartCondition.Field.allCases.map { ($0, fieldTitle($0)) }, width: 170)
                            PulsePicker(title: String(localized: "Comparison"), selection: $condition.comparison,
                                        options: SmartCondition.Comparison.allCases.map { ($0, comparisonTitle($0)) }, width: 160)
                            PulseTextField(prompt: placeholder(condition.field), text: $condition.value)
                                .accessibilityLabel(Text("Value"))
                            Button {
                                filter.conditions.removeAll { $0.id == condition.id }
                            } label: { Image(systemName: "minus") }
                            .buttonStyle(PulseIconButtonStyle(size: 26))
                            .disabled(filter.conditions.count == 1)
                            .pulseHelp(String(localized: "Remove this condition"))
                            .accessibilityLabel(Text("Remove condition"))
                        }
                    }
                }
                HStack(spacing: 8) {
                    Button {
                        filter.conditions.append(SmartCondition(field: .name, comparison: .contains, value: ""))
                    } label: { Image(systemName: "plus") }
                    .buttonStyle(PulseIconButtonStyle(size: 26))
                    .pulseHelp(String(localized: "Add a condition"))
                    .accessibilityLabel(Text("Add Condition"))
                    Text(String(localized: "Add condition")).font(Pulse.small).foregroundStyle(Pulse.text2)
                        .accessibilityHidden(true)
                }
                PulseModalFooter(hint: nil) {
                    Text(String(localized: "Matches \(matches) torrent(s) now"))
                        .font(Pulse.small).foregroundStyle(Pulse.text3)
                    Spacer()
                    Button(String(localized: "Cancel")) { dismiss() }
                    Button(String(localized: "Save")) { onSave(filter); dismiss() }
                        .buttonStyle(.pulsePrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(filter.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var isNew: Bool { initialName.isEmpty }

    private func fieldTitle(_ f: SmartCondition.Field) -> String {
        switch f {
        case .name: String(localized: "Name")
        case .label: String(localized: "Label")
        case .tracker: String(localized: "Tracker")
        case .savePath: String(localized: "Location")
        case .status: String(localized: "Status")
        case .progress: String(localized: "Progress (%)")
        case .ratio: String(localized: "Ratio")
        case .size: String(localized: "Size (MiB)")
        case .addedWithinDays: String(localized: "Added within (days)")
        case .downloadSpeed: String(localized: "Download (KiB/s)")
        case .uploadSpeed: String(localized: "Upload (KiB/s)")
        case .isPrivate: String(localized: "Private")
        }
    }

    private func comparisonTitle(_ c: SmartCondition.Comparison) -> String {
        switch c {
        case .contains: String(localized: "contains")
        case .doesNotContain: String(localized: "doesn’t contain")
        case .equals: String(localized: "is")
        case .greaterThan: String(localized: "is greater than")
        case .lessThan: String(localized: "is less than")
        }
    }

    private func placeholder(_ f: SmartCondition.Field) -> String {
        switch f {
        case .isPrivate: "true / false"
        case .progress, .ratio, .size, .addedWithinDays, .downloadSpeed, .uploadSpeed: "0"
        default: String(localized: "Text")
        }
    }
}
