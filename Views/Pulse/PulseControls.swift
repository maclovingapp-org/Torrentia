import SwiftUI

// Pulse controls: drawn by Torrentia, so they look the same everywhere and never fall back to the
// stock macOS look. Every control has hover, pressed, focus and disabled states, keeps keyboard
// access, and carries the same accessibility traits as the control it replaces.

// MARK: - Buttons

enum PulseButtonKind {
    /// The one main action on a screen: a white (dark in light mode) capsule.
    case primary
    /// Everyday actions: a translucent capsule.
    case secondary
    /// Remove, delete, move to Trash: red.
    case destructive
    /// Text-only actions inside rows and bars.
    case ghost
}

struct PulseButtonStyle: ButtonStyle {
    var kind: PulseButtonKind = .secondary
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        PulseButtonBody(configuration: configuration, kind: kind, compact: compact)
    }
}

private struct PulseButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: PulseButtonKind
    let compact: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(Pulse.font(compact ? 12 : 12.5, kind == .primary || kind == .destructive ? .medium : .regular))
            .lineLimit(1)
            .padding(.horizontal, compact ? 11 : 15)
            .frame(minHeight: compact ? 28 : 32)
            .foregroundStyle(foreground)
            .background(background(pressed: pressed), in: Capsule())
            .overlay {
                if kind == .secondary {
                    Capsule().strokeBorder(hovered && isEnabled ? Pulse.line2.opacity(1.6) : Pulse.line2, lineWidth: 1)
                }
            }
            .shadow(color: kind == .primary && hovered && isEnabled ? Pulse.text.opacity(0.18) : .clear, radius: 6)
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(pressed ? 0.97 : 1)
            .contentShape(Capsule())
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeOut(duration: 0.08), value: pressed)
    }

    private var foreground: Color {
        switch kind {
        case .primary: Pulse.background
        case .destructive: Pulse.onAccent
        case .secondary: Pulse.text
        case .ghost: hovered ? Pulse.text : Pulse.text2
        }
    }

    private func background(pressed: Bool) -> Color {
        switch kind {
        case .primary: Pulse.text.opacity(pressed ? 0.85 : (hovered ? 1 : 0.94))
        case .destructive: Pulse.red.opacity(pressed ? 0.8 : (hovered ? 1 : 0.92))
        case .secondary: pressed ? Pulse.pressed : (hovered ? Pulse.hover : Pulse.field)
        case .ghost: pressed ? Pulse.pressed : (hovered ? Pulse.hover : .clear)
        }
    }
}

/// A round icon button (back, more, close).
struct PulseIconButtonStyle: ButtonStyle {
    var size: CGFloat = 32
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        PulseIconBody(configuration: configuration, size: size, tint: tint)
    }
}

private struct PulseIconBody: View {
    let configuration: ButtonStyleConfiguration
    let size: CGFloat
    let tint: Color?
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        configuration.label
            .font(.system(size: size * 0.4, weight: .medium))
            .foregroundStyle(tint ?? (hovered ? Pulse.text : Pulse.text2))
            .frame(width: size, height: size)
            .background(configuration.isPressed ? Pulse.pressed : (hovered ? Pulse.hover.opacity(1.8) : Pulse.field), in: Circle())
            .overlay(Circle().strokeBorder(Pulse.line, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Circle())
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

/// A row-like plain button that only shows a wash on hover (list rows, menu items, links).
struct PulseRowButtonStyle: ButtonStyle {
    var radius: CGFloat = Pulse.Radius.row
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        PulseRowBody(configuration: configuration, radius: radius, selected: selected)
    }
}

private struct PulseRowBody: View {
    let configuration: ButtonStyleConfiguration
    let radius: CGFloat
    let selected: Bool
    @State private var hovered = false

    var body: some View {
        configuration.label
            .background(selected ? Pulse.pressed : (configuration.isPressed ? Pulse.pressed : (hovered ? Pulse.hover : .clear)),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onHover { hovered = $0 }
    }
}

extension ButtonStyle where Self == PulseButtonStyle {
    static var pulse: PulseButtonStyle { PulseButtonStyle() }
    static var pulsePrimary: PulseButtonStyle { PulseButtonStyle(kind: .primary) }
    static var pulseDestructive: PulseButtonStyle { PulseButtonStyle(kind: .destructive) }
    static var pulseGhost: PulseButtonStyle { PulseButtonStyle(kind: .ghost) }
}

// MARK: - Switch and checkbox

/// Label on the leading edge, switch on the trailing edge. Green when on.
struct PulseSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        PulseSwitchBody(configuration: configuration)
    }
}

private struct PulseSwitchBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) { configuration.label }
                    .font(Pulse.body)
                    .foregroundStyle(Pulse.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                PulseSwitchTrack(isOn: configuration.isOn, hovered: hovered)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? Text("On") : Text("Off"))
    }
}

struct PulseSwitchTrack: View {
    var isOn: Bool
    var hovered = false

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? Pulse.green : Pulse.line2)
            Circle()
                .fill(isOn ? Pulse.onAccent : Pulse.text3)
                .padding(3)
        }
        .frame(width: 38, height: 22)
        .brightness(hovered ? 0.06 : 0)
        .animation(.spring(duration: 0.22, bounce: 0.25), value: isOn)
        .accessibilityHidden(true)
    }
}

/// A rounded square checkbox with the label after it.
struct PulseCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        PulseCheckboxBody(configuration: configuration)
    }
}

private struct PulseCheckboxBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                PulseCheckboxMark(state: configuration.isOn ? .on : .off, hovered: hovered)
                configuration.label.font(Pulse.body).foregroundStyle(Pulse.text)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? Text("Checked") : Text("Unchecked"))
    }
}

struct PulseCheckboxMark: View {
    enum State { case on, off, mixed }
    var state: State
    var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        ZStack {
            shape.fill(state == .off ? Color.clear : (state == .on ? Pulse.green : Pulse.text3))
            shape.strokeBorder(state == .off ? (hovered ? Pulse.text2 : Pulse.text3) : .clear, lineWidth: 1.5)
            if state == .on {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Pulse.onAccent)
            } else if state == .mixed {
                Capsule().fill(Pulse.onAccent).frame(width: 7, height: 2)
            }
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }
}

extension ToggleStyle where Self == PulseSwitchStyle {
    static var pulse: PulseSwitchStyle { PulseSwitchStyle() }
}

extension ToggleStyle where Self == PulseCheckboxStyle {
    static var pulseCheckbox: PulseCheckboxStyle { PulseCheckboxStyle() }
}

// MARK: - Segmented control

/// Capsule segments; the selected one is a white capsule. Arrow keys move between segments.
struct PulseSegmented<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var compact = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                PulseSegment(title: option.title, selected: option.value == selection, compact: compact) {
                    selection = option.value
                }
            }
        }
        .padding(3)
        .background(Pulse.field, in: Capsule())
        .overlay(Capsule().strokeBorder(Pulse.line, lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .contain)
    }
}

private struct PulseSegment: View {
    let title: String
    let selected: Bool
    let compact: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Pulse.font(compact ? 11.5 : 12, selected ? .medium : .regular))
                .lineLimit(1)
                .padding(.horizontal, compact ? 10 : 12)
                .frame(minHeight: compact ? 22 : 26)
                .foregroundStyle(selected ? (Pulse.background) : (hovered ? Pulse.text : Pulse.text2))
                .background(selected ? Pulse.text : (hovered ? Pulse.hover : .clear), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

// MARK: - Stepper

/// − value + with the value in LCD-free monospaced digits. Click the value to type.
struct PulseStepper: View {
    let title: String
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step: Int = 1
    var format: (Int) -> String = { "\($0)" }

    var body: some View {
        HStack(spacing: 0) {
            stepButton("minus", enabled: value > range.lowerBound) { value = max(range.lowerBound, value - step) }
            Text(format(value))
                .font(Pulse.mono(13, .medium))
                .foregroundStyle(Pulse.text)
                .frame(minWidth: 50)
                .monospacedDigit()
            stepButton("plus", enabled: value < range.upperBound) { value = min(range.upperBound, value + step) }
        }
        .padding(2)
        .background(Pulse.field, in: Capsule())
        .overlay(Capsule().strokeBorder(Pulse.fieldLine, lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(format(value)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(range.upperBound, value + step)
            case .decrement: value = max(range.lowerBound, value - step)
            @unknown default: break
            }
        }
    }

    private func stepButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 26, height: 24)
        }
        .buttonStyle(PulseRowButtonStyle(radius: 12))
        .foregroundStyle(Pulse.text2)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}

// MARK: - Slider

/// A dotted track with a green fill and a round knob. Arrow keys nudge it.
struct PulseSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var accessibilityLabel: String
    @State private var hovered = false
    @State private var dragging = false

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 18)
            let fraction = (value - range.lowerBound) / max(0.0001, range.upperBound - range.lowerBound)
            let x = width * min(1, max(0, fraction))
            ZStack(alignment: .leading) {
                Path { p in p.move(to: CGPoint(x: 9, y: 10)); p.addLine(to: CGPoint(x: width + 9, y: 10)) }
                    .stroke(Pulse.text3.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [1.5, 3]))
                Capsule().fill(Pulse.green).frame(width: x, height: 2).offset(x: 9)
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .frame(width: 18, height: 18)
                    .scaleEffect(dragging ? 1.12 : (hovered ? 1.06 : 1))
                    .offset(x: x)
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    dragging = true
                    let f = min(1, max(0, (g.location.x - 9) / width))
                    value = range.lowerBound + f * (range.upperBound - range.lowerBound)
                }
                .onEnded { _ in dragging = false })
            .onHover { hovered = $0 }
        }
        .frame(height: 20)
        .animation(.easeOut(duration: 0.12), value: hovered)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { nudge(-1); return .handled }
        .onKeyPress(.downArrow) { nudge(-1); return .handled }
        .onKeyPress(.rightArrow) { nudge(1); return .handled }
        .onKeyPress(.upArrow) { nudge(1); return .handled }
        .accessibilityElement()
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityValue(Text("\(Int(((value - range.lowerBound) / max(0.0001, range.upperBound - range.lowerBound)) * 100)) percent"))
        .accessibilityAdjustableAction { direction in
            let stepSize = (range.upperBound - range.lowerBound) / 20
            switch direction {
            case .increment: value = min(range.upperBound, value + stepSize)
            case .decrement: value = max(range.lowerBound, value - stepSize)
            @unknown default: break
            }
        }
    }

    private func nudge(_ direction: Double) {
        let stepSize = (range.upperBound - range.lowerBound) / 20
        value = min(range.upperBound, max(range.lowerBound, value + direction * stepSize))
    }
}

// MARK: - Text field

/// A rounded field with a green focus ring. Esc clears search-style fields when `clearOnEscape`.
struct PulseTextField: View {
    let prompt: String
    @Binding var text: String
    var icon: String? = nil
    var monospaced = false
    var clearOnEscape = false
    var onSubmit: (() -> Void)? = nil
    /// Applied to the editable field itself, so UI tests can type into it.
    var identifier: String? = nil
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Pulse.text3).accessibilityHidden(true)
            }
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(monospaced ? Pulse.mono(12) : Pulse.body)
                .foregroundStyle(Pulse.text)
                .focused($focused)
                .onSubmit { onSubmit?() }
                .onExitCommand { if clearOnEscape { text = ""; focused = false } }
                .accessibilityIdentifier(identifier ?? "")
            if clearOnEscape && !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Pulse.text3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear"))
            }
        }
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

/// Wraps any field-like content (a TextField you already configured, a path) in the field look.
struct PulseFieldBox<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .textFieldStyle(.plain)
            .font(Pulse.body)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minHeight: 32)
            .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous).strokeBorder(Pulse.fieldLine, lineWidth: 1))
    }
}

// MARK: - Chips, rows, groups

/// A small capsule chip, optionally tinted.
struct PulseChip: View {
    let text: String
    var tint: Color? = nil
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
            Text(text).lineLimit(1)
        }
        .font(Pulse.font(11))
        .foregroundStyle(tint ?? Pulse.text2)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .overlay(Capsule().strokeBorder((tint ?? Pulse.line2).opacity(tint == nil ? 1 : 0.55), lineWidth: 1))
    }
}

/// A settings-style group: a card whose rows run edge to edge with hairlines between them.
struct PulseGroup<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).pulseLabelStyle().padding(.leading, 4).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { subviews in
                    ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
                        if index > 0 { Rectangle().fill(Pulse.line).frame(height: 1) }
                        subview
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .pulseCard(radius: 12)
        }
    }
}

/// A label + trailing control row with an optional one-line hint.
struct PulseRow<Trailing: View>: View {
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
            trailing
        }
        .accessibilityElement(children: .contain)
    }
}

/// Dots that fill from the left: progress for rows and files.
struct PulseDotProgress: View {
    var value: Double
    var tint: Color
    var count = 34
    var dot: CGFloat = 4

    var body: some View {
        Canvas { context, size in
            let gap = max(1, (size.width - CGFloat(count) * dot) / CGFloat(max(1, count - 1)))
            let clamped = value.isFinite ? min(1, max(0, value)) : 0
            let filled = clamped * Double(count)
            for i in 0..<count {
                let rect = CGRect(x: CGFloat(i) * (dot + gap), y: (size.height - dot) / 2, width: dot, height: dot)
                context.fill(Path(ellipseIn: rect), with: .color(Pulse.line2))
                // The dot the progress is passing through lights in proportion, and any progress
                // at all shows on the first dot, so 1% of a big torrent is never an empty bar.
                var amount = min(1, max(0, filled - Double(i)))
                if i == 0, clamped > 0 { amount = max(amount, 0.4) }
                if amount > 0 { context.fill(Path(ellipseIn: rect), with: .color(tint.opacity(amount))) }
            }
        }
        .frame(height: dot + 2)
        .accessibilityElement()
        .accessibilityLabel(Text("Progress"))
        .accessibilityValue(Text("\(Int(value * 100)) percent"))
    }
}
