import AppKit
import SwiftUI

// The Pulse window frame shared by the RSS and Help windows: a sidebar on the dotted window
// background beside one card that holds the screen and its top bar. Drawn directly, so no system
// split view, toolbar or source-list highlight appears.

enum WindowMetrics {
    static let sidebarWidth: CGFloat = 228
    /// Sidebar content starts below the window's traffic lights.
    static let trafficLightsInset: CGFloat = 46
    /// The margin around the card.
    static let cardMargin: CGFloat = 12
    static let cardRadius: CGFloat = Pulse.Radius.card
    static let barControlHeight: CGFloat = 32
    static let barPadding: CGFloat = 14
}

/// A sidebar and a card on the Pulse window background.
struct WindowFrame<Sidebar: View, Content: View>: View {
    @ViewBuilder var sidebar: Sidebar
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: WindowMetrics.sidebarWidth)
                .frame(maxHeight: .infinity)
            content
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .pulseCard()
                .padding([.top, .trailing, .bottom], WindowMetrics.cardMargin)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// A list used as a sidebar: no system background or selection drawing, clear of the traffic
    /// lights. Rows should draw their own selection with `PulseSidebarRowStyle`.
    func windowSidebarList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 30)
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: WindowMetrics.trafficLightsInset)
            }
    }
}

/// A sidebar row's icon and title.
struct SidebarLabel: View {
    let title: String
    let symbol: String
    var tint: Color? = nil

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint ?? Pulse.text2)
                .frame(width: 22, height: 22)
                .background(Pulse.field, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            Text(title).font(Pulse.small).foregroundStyle(Pulse.text).lineLimit(1)
        }
    }
}

/// A sidebar button that draws its own selection: a white row when selected, a wash on hover.
struct PulseSidebarRow: View {
    let title: String
    let symbol: String
    var count: Int? = nil
    var tint: Color? = nil
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(selected ? Color.white : (tint ?? Pulse.text2))
                    .frame(width: 22, height: 22)
                    .background(selected ? Color.black : Pulse.field, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(title).font(Pulse.small).lineLimit(1)
                Spacer(minLength: 4)
                if let count { Text("\(count)").font(Pulse.mono(10.5)).opacity(0.6) }
            }
            .foregroundStyle(selected ? Pulse.background : (hovered ? Pulse.text : Pulse.text2))
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
            .background(selected ? Pulse.text : (hovered ? Pulse.hover : .clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// The bar across the top of a screen, inside the card.
struct TopBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 10) { content }
            .padding(.horizontal, WindowMetrics.barPadding)
            .padding(.top, WindowMetrics.barPadding)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
    }
}

/// A screen's title, at the leading end of the bar.
struct BarTitle: View {
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(Pulse.headline)
                .foregroundStyle(Pulse.text)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(Pulse.caption)
                    .foregroundStyle(Pulse.text3)
            }
        }
        .lineLimit(1)
        .padding(.leading, 6)
        .accessibilityElement(children: .combine)
    }
}

/// A capsule holding one or more bar buttons.
struct BarGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(.horizontal, 3)
            .frame(height: WindowMetrics.barControlHeight)
            .background(Pulse.field, in: Capsule())
            .overlay(Capsule().strokeBorder(Pulse.line, lineWidth: 1))
    }
}

/// A button inside a `BarGroup`: plain, with a soft wash on hover.
struct BarButtonStyle: ButtonStyle {
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        BarButtonBody(configuration: configuration, tint: tint)
    }
}

private struct BarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color?
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 8)
            .frame(minWidth: 30, minHeight: WindowMetrics.barControlHeight - 6)
            .foregroundStyle(tint ?? (isHovered ? Pulse.text : Pulse.text2))
            .opacity(isEnabled ? 1 : 0.35)
            .background(configuration.isPressed ? Pulse.pressed : (isHovered && isEnabled ? Pulse.hover : .clear), in: Capsule())
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
    }
}

/// An icon-only bar button. `tint` marks an active state.
struct BarIconButton: View {
    let title: String
    let symbol: String
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).accessibilityLabel(title)
        }
        .buttonStyle(BarButtonStyle(tint: tint))
        .pulseHelp(title)
    }
}

/// The search field: a capsule with a magnifier, plain text and a clear button. Esc clears it.
struct BarSearchField: View {
    @Binding var text: String
    let prompt: String
    var focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(Pulse.text3)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(Pulse.small)
                .focused(focus)
                .onExitCommand { text = ""; focus.wrappedValue = false }
                .accessibilityIdentifier("search-field")
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Pulse.text3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.horizontal, 12)
        .frame(height: WindowMetrics.barControlHeight)
        .frame(minWidth: 170, idealWidth: 260, maxWidth: 300)
        .background(Pulse.field, in: Capsule())
        .overlay(Capsule().strokeBorder(focus.wrappedValue ? Pulse.green : Pulse.line, lineWidth: focus.wrappedValue ? 1.5 : 1))
    }
}

/// The label of a bar's main action. Use inside a `Button` with `.buttonStyle(.pulsePrimary)`.
struct BarProminentLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol).labelStyle(.titleAndIcon)
    }
}

/// The main action's look for a label that isn't inside a Pulse button (kept for older callers).
struct BarProminentMenuLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(Pulse.font(12.5, .medium))
            .foregroundStyle(Pulse.background)
            .padding(.horizontal, 15)
            .frame(minHeight: 32)
            .background(Pulse.text, in: Capsule())
            .contentShape(Capsule())
    }
}

extension View {
    /// Columns must not publish a content-derived minimum size to AppKit (it can loop the
    /// constraint pass); widths are set explicitly and content adapts instead.
    func splitColumnContent() -> some View {
        frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }
}
