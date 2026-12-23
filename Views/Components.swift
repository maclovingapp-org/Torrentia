import SwiftUI
import TorrentiaDomain

/// A thin progress bar in the Pulse palette. Shapes only, so long lists cost nothing when idle.
struct TransferProgressBar: View {
    var value: Double
    var tint: Color
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Pulse.line2)
                Capsule().fill(tint)
                    .frame(width: max(value > 0 ? height : 0, proxy.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Symbol + text status, e.g. "⬇ Downloading". The word always comes with the colour.
struct StatusBadge: View {
    let style: StateStyle
    var compact = false

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(style.tint).frame(width: 7, height: 7).shadow(color: style.tint.opacity(0.8), radius: 3)
            Text(style.title).lineLimit(1)
        }
        .font(compact ? Pulse.small : Pulse.body)
        .foregroundStyle(Pulse.text2)
        .accessibilityElement(children: .combine)
    }
}

/// A label as a tinted capsule.
struct LabelChip: View {
    let label: TorrentLabel
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(label.color.color).frame(width: 7, height: 7)
            Text(label.name).lineLimit(1)
        }
        .font(Pulse.font(11.5))
        .foregroundStyle(Pulse.text)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(label.color.color.opacity(0.14), in: Capsule())
        .overlay(Capsule().strokeBorder(label.color.color.opacity(0.4), lineWidth: 1))
    }
}

/// Key/value rows with hairlines between them.
struct InfoGrid<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
                    if index > 0 { Rectangle().fill(Pulse.line).frame(height: 1) }
                    subview
                }
            }
        }
    }
}

struct InfoRow: View {
    let title: String
    let value: String
    var monospaced = false
    var selectable = false

    init(_ title: String, _ value: String, monospaced: Bool = false, selectable: Bool = false) {
        self.title = title; self.value = value; self.monospaced = monospaced; self.selectable = selectable
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(title)
                .font(Pulse.small)
                .foregroundStyle(Pulse.text3)
                .lineLimit(1)
                .frame(minWidth: 96, alignment: .leading)
            Group {
                if selectable { Text(value).textSelection(.enabled) } else { Text(value) }
            }
            .font(monospaced ? Pulse.mono(11.5) : Pulse.mono(12))
            .foregroundStyle(Pulse.text)
            .lineLimit(monospaced ? 1 : 3)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// Section header: a small uppercase label.
struct PaneHeader: View {
    let title: String
    var systemImage: String?
    var body: some View {
        HStack(spacing: 6) {
            Text(title).pulseLabelStyle()
            Spacer()
        }
        .padding(.top, 4)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A small "?" button that explains a setting in a Pulse popover.
struct HelpButton: View {
    let text: String
    @State private var shown = false
    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "questionmark").font(.system(size: 9, weight: .bold))
        }
        .buttonStyle(PulseIconButtonStyle(size: 20))
        .accessibilityLabel(Text("Help"))
        .accessibilityHint(Text(text))
        .pulsePopover(isPresented: $shown) {
            Text(text)
                .font(Pulse.small)
                .foregroundStyle(Pulse.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
        }
    }
}

/// Byte-per-second speed entry in kB/s; 0 means unlimited.
struct SpeedLimitField: View {
    let title: String
    @Binding var bytesPerSecond: Int
    @FocusState private var focused: Bool

    var body: some View {
        PulseRow(title: title) {
            HStack(spacing: 8) {
                if bytesPerSecond == 0 && !focused {
                    Text(String(localized: "Unlimited")).font(Pulse.small).foregroundStyle(Pulse.text3)
                }
                HStack(spacing: 4) {
                    // Saves on every keystroke, so closing a popover or pressing Save right after
                    // typing never loses the value (a value/format field only commits on Return).
                    TextField(title, text: Binding(
                        get: { bytesPerSecond == 0 && focused ? "" : String(bytesPerSecond / 1000) },
                        set: { text in
                            let digits = text.filter(\.isNumber)
                            bytesPerSecond = digits.isEmpty ? 0 : min(Int(digits.prefix(9)) ?? 0, 9_999_999) * 1000
                        }))
                        .textFieldStyle(.plain)
                        .labelsHidden()
                        .font(Pulse.mono(12.5))
                        .multilineTextAlignment(.trailing)
                        .focused($focused)
                        .frame(width: 64)
                    Text("kB/s").font(Pulse.mono(11)).foregroundStyle(Pulse.text3)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous)
                    .strokeBorder(focused ? Pulse.green : Pulse.fieldLine, lineWidth: focused ? 1.5 : 1))
            }
        }
    }
}

extension View {
    /// The Pulse surface for floating bars and panels: the card fill and a hairline, or an opaque
    /// fill when transparency is reduced. (Kept under its old name for existing callers.)
    @ViewBuilder
    func torrentiaGlass<S: Shape>(in shape: S, interactive: Bool = false, tint: Color? = nil, reduceTransparency: Bool) -> some View {
        self.background(Pulse.card, in: shape)
            .overlay(shape.stroke(Pulse.line2, lineWidth: 1))
    }
}

/// Label leading, Pulse switch trailing.
struct TrailingSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        PulseSwitchStyle().makeBody(configuration: configuration)
    }
}
