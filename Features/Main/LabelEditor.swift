import SwiftUI
import TorrentiaDomain

/// New or edit label: name, colour and symbol, with a live preview.
struct LabelEditor: View {
    @State var label: TorrentLabel
    let onSave: (TorrentLabel) -> Void
    @Environment(\.pulseDismiss) private var dismiss
    private let isNew: Bool

    init(label: TorrentLabel, onSave: @escaping (TorrentLabel) -> Void) {
        _label = State(initialValue: label)
        self.onSave = onSave
        isNew = label.name.isEmpty
    }

    var body: some View {
        PulseModalCard(width: 420) {
            VStack(alignment: .leading, spacing: 16) {
                PulseModalHeader(title: isNew ? String(localized: "New label") : String(localized: "Edit label"),
                                 subtitle: String(localized: "Labels group torrents and can remember a download folder."))
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "Name")).pulseLabelStyle()
                    PulseTextField(prompt: String(localized: "For example, Linux"), text: $label.name)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(localized: "Colour")).pulseLabelStyle()
                    HStack(spacing: 8) {
                        ForEach(LabelColor.allCases) { color in
                            Button { label.color = color } label: {
                                Circle().fill(color.color).frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(Pulse.text, lineWidth: label.color == color ? 2 : 0).padding(-3))
                            }
                            .buttonStyle(.plain)
                            .pulseHelp(color.displayName)
                            .accessibilityLabel(Text(color.displayName))
                            .accessibilityAddTraits(label.color == color ? .isSelected : [])
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(String(localized: "Symbol")).pulseLabelStyle()
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 6), count: 10), alignment: .leading, spacing: 6) {
                        ForEach(TorrentLabel.suggestedSymbols, id: \.self) { symbol in
                            Button { label.symbolName = symbol } label: {
                                Image(systemName: symbol).font(.system(size: 12))
                                    .frame(width: 32, height: 28)
                                    .foregroundStyle(label.symbolName == symbol ? Pulse.text : Pulse.text2)
                                    .background(label.symbolName == symbol ? Pulse.pressed : Pulse.field, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(label.symbolName == symbol ? Pulse.green : Pulse.line, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(symbol))
                        }
                    }
                }
                PulseModalFooter(hint: nil) {
                    LabelChip(label: label.name.isEmpty ? TorrentLabel(name: String(localized: "Preview"), color: label.color, symbolName: label.symbolName) : label)
                    Spacer()
                    Button(String(localized: "Cancel")) { dismiss() }
                    Button(String(localized: "Save")) { onSave(label); dismiss() }
                        .buttonStyle(.pulsePrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(label.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
