import AppKit
import SwiftUI

// In-window replacements for sheets, alerts, popovers, context menus, dropdowns and tooltips.
// Each window root applies `.pulseWindow()`, which owns a `PulseOverlayCenter`; presenters anywhere
// below push layers into it, and the root draws them above everything else in the window.

@MainActor @Observable
final class PulseOverlayCenter {
    struct Layer: Identifiable {
        enum Kind { case modal, popup, tooltip }
        let id: String
        var kind: Kind
        /// For popups and tooltips: the frame to anchor to, in the window's global space.
        var anchor: CGRect = .zero
        var content: AnyView
        var dismiss: () -> Void
    }

    var layers: [Layer] = []

    func show(_ layer: Layer) {
        // A modal or popup clears any tooltip, and a tooltip never shows over one.
        if layer.kind == .tooltip { guard !layers.contains(where: { $0.kind != .tooltip }) else { return } }
        else { layers.removeAll { $0.kind == .tooltip } }
        if let index = layers.firstIndex(where: { $0.id == layer.id }) { layers[index] = layer } else { layers.append(layer) }
    }

    func hide(_ id: String) { layers.removeAll { $0.id == id } }

    /// Closes the topmost popup or modal (Esc).
    func dismissTop() {
        guard let top = layers.last(where: { $0.kind != .tooltip }) else { return }
        top.dismiss()
        hide(top.id)
    }

    var hasModal: Bool { layers.contains { $0.kind == .modal } }
}

private struct PulseOverlayCenterKey: EnvironmentKey {
    static let defaultValue: PulseOverlayCenter? = nil
}

/// Closes the Pulse modal or popup the view is shown in. Use it like `@Environment(\.dismiss)`.
struct PulseDismissAction: @unchecked Sendable {
    var action: () -> Void = {}
    func callAsFunction() { action() }
}

private struct PulseDismissKey: EnvironmentKey {
    static let defaultValue = PulseDismissAction()
}

extension EnvironmentValues {
    var pulseOverlay: PulseOverlayCenter? {
        get { self[PulseOverlayCenterKey.self] }
        set { self[PulseOverlayCenterKey.self] = newValue }
    }
    var pulseDismiss: PulseDismissAction {
        get { self[PulseDismissKey.self] }
        set { self[PulseDismissKey.self] = newValue }
    }
}

// MARK: - Window root

extension View {
    /// Applies Pulse to a window: fonts, default control styles, the dotted background and the
    /// overlay host for modals, menus and tooltips.
    func pulseWindow(background: Bool = true) -> some View {
        modifier(PulseWindowModifier(drawsBackground: background))
    }
}

private struct PulseWindowModifier: ViewModifier {
    let drawsBackground: Bool
    @State private var center = PulseOverlayCenter()

    func body(content: Content) -> some View {
        content
            .modifier(PulseDefaults(center: center))
            // While a modal is up the window behind it takes no clicks, keys or VoiceOver focus.
            .disabled(center.hasModal)
            .accessibilityHidden(center.hasModal)
            .background { if drawsBackground { ZStack { Pulse.background; PulseStarfield() }.ignoresSafeArea() } }
            // The host sits outside `content`, so it gets the same defaults: modals, popups and
            // menus use Pulse controls and can open popups of their own.
            .overlay { PulseOverlayHost(center: center).modifier(PulseDefaults(center: center)).ignoresSafeArea() }
    }
}

/// Fonts, colours, control styles and the overlay centre every Pulse view expects.
private struct PulseDefaults: ViewModifier {
    let center: PulseOverlayCenter
    func body(content: Content) -> some View {
        content
            .font(Pulse.body)
            .foregroundStyle(Pulse.text)
            .tint(Pulse.green)
            .toggleStyle(.pulse)
            .buttonStyle(.pulse)
            // No system scroll bars anywhere (they'd show as grey macOS chrome when the Mac is set
            // to always show them); scrolling still works with the trackpad, wheel and keyboard.
            .scrollIndicators(.never)
            .environment(\.pulseOverlay, center)
    }
}

private struct PulseOverlayHost: View {
    let center: PulseOverlayCenter
    @Environment(\.self) private var environment

    var body: some View {
        let policy = VisualPolicy(environment: environment)
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                ForEach(center.layers) { layer in
                    switch layer.kind {
                    case .modal:
                        ZStack {
                            Rectangle()
                                .fill(Color.black.opacity(0.55))
                                .background(.ultraThinMaterial.opacity(policy.reduceTransparency ? 0 : 0.6))
                                .contentShape(Rectangle())
                                .onTapGesture {}
                                .accessibilityHidden(true)
                            layer.content
                                .environment(\.pulseDismiss, PulseDismissAction { layer.dismiss(); center.hide(layer.id) })
                                .transition(.scale(scale: 0.97).combined(with: .opacity))
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    case .popup:
                        ZStack(alignment: .topLeading) {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { layer.dismiss(); center.hide(layer.id) }
                                .accessibilityHidden(true)
                            PopupPlacement(anchor: layer.anchor.offsetBy(dx: -origin.x, dy: -origin.y), bounds: proxy.size) {
                                layer.content
                                    .environment(\.pulseDismiss, PulseDismissAction { layer.dismiss(); center.hide(layer.id) })
                            }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    case .tooltip:
                        PopupPlacement(anchor: layer.anchor.offsetBy(dx: -origin.x, dy: -origin.y), bounds: proxy.size, gap: 6) {
                            layer.content
                        }
                        .allowsHitTesting(false)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    }
                }
            }
            .animation(policy.animation(.smooth(duration: 0.18)), value: center.layers.map(\.id))
        }
        // Esc closes the topmost modal or popup, wherever focus is.
        .background {
            if center.layers.contains(where: { $0.kind != .tooltip }) {
                Button("") { center.dismissTop() }
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Places a popup below its anchor (or above when there's no room), kept inside the window.
private struct PopupPlacement<Content: View>: View {
    let anchor: CGRect
    let bounds: CGSize
    var gap: CGFloat = 6
    @ViewBuilder var content: Content
    @State private var size: CGSize = .zero

    var body: some View {
        let below = anchor.maxY + gap + size.height <= bounds.height - 8
        let y = below ? anchor.maxY + gap : max(8, anchor.minY - gap - size.height)
        // Buttons on the right half open their popup leftwards (right edges line up), so it
        // stays over the card it belongs to instead of hanging off the side.
        let preferred = anchor.midX > bounds.width / 2 && anchor.width > 0 ? anchor.maxX - size.width : anchor.minX
        let x = min(max(8, preferred), max(8, bounds.width - size.width - 8))
        content
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .offset(x: x, y: y)
            .opacity(size == .zero ? 0 : 1)
    }
}

// MARK: - Modals

/// The glass card every modal sits on.
struct PulseModalCard<Content: View>: View {
    var width: CGFloat? = nil
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Pulse.Radius.sheet, style: .continuous)
        content
            .padding(24)
            .frame(width: width)
            .background {
                ZStack {
                    Pulse.card
                    RadialGradient(colors: [Pulse.seeding.opacity(0.22), .clear], center: UnitPoint(x: 0.5, y: -0.12), startRadius: 0, endRadius: 360)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.6), radius: 40, y: 20)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
    }
}

/// A modal's title and one-line explanation.
struct PulseModalHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Pulse.font(20, .regular, relativeTo: .title2)).foregroundStyle(Pulse.text)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(Pulse.small).foregroundStyle(Pulse.text2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Modal footer: a keyboard hint, then the buttons trailing.
struct PulseModalFooter<Buttons: View>: View {
    var hint: String? = String(localized: "esc · return")
    @ViewBuilder var buttons: Buttons

    var body: some View {
        HStack(spacing: 8) {
            if let hint { Text(hint).font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3) }
            Spacer(minLength: 12)
            buttons
        }
    }
}

extension View {
    /// Shows `content` as a Pulse modal while `isPresented` is true.
    func pulseSheet<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                   @ViewBuilder content: @escaping () -> Content) -> some View {
        modifier(PulseSheetModifier(isPresented: isPresented, onDismiss: onDismiss, sheet: content))
    }

    /// Shows `content(item)` as a Pulse modal while `item` is non-nil.
    func pulseSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                       @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        modifier(PulseItemSheetModifier(item: item, onDismiss: onDismiss, sheet: content))
    }
}

private struct PulseSheetModifier<Sheet: View>: ViewModifier {
    @Binding var isPresented: Bool
    var onDismiss: (() -> Void)?
    var sheet: () -> Sheet
    @Environment(\.pulseOverlay) private var center
    @State private var id = UUID().uuidString

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { _, shown in sync(shown) }
            .onDisappear { center?.hide(id) }
    }

    private func sync(_ shown: Bool) {
        guard let center else { return }
        if shown {
            let binding = $isPresented
            let onDismiss = onDismiss
            let layerID = id
            center.show(.init(id: id, kind: .modal, content: AnyView(sheet()), dismiss: { [weak center] in
                let wasShowing = center?.layers.contains { $0.id == layerID } ?? false
                binding.wrappedValue = false
                if wasShowing { onDismiss?() }
            }))
        } else if center.layers.contains(where: { $0.id == id }) {
            center.hide(id)
            onDismiss?()
        }
    }
}

private struct PulseItemSheetModifier<Item: Identifiable, Sheet: View>: ViewModifier {
    @Binding var item: Item?
    var onDismiss: (() -> Void)?
    var sheet: (Item) -> Sheet
    @Environment(\.pulseOverlay) private var center
    @State private var id = UUID().uuidString

    func body(content: Content) -> some View {
        content
            .onChange(of: item.map { AnyHashable($0.id) }, initial: true) { _, _ in sync() }
            .onDisappear { center?.hide(id) }
    }

    private func sync() {
        guard let center else { return }
        if let current = item {
            let binding = $item
            let onDismiss = onDismiss
            let layerID = id
            center.show(.init(id: id, kind: .modal, content: AnyView(sheet(current)), dismiss: { [weak center] in
                let wasShowing = center?.layers.contains { $0.id == layerID } ?? false
                binding.wrappedValue = nil
                if wasShowing { onDismiss?() }
            }))
        } else if center.layers.contains(where: { $0.id == id }) {
            center.hide(id)
            onDismiss?()
        }
    }
}

// MARK: - Confirmations (replace alerts)

struct PulseConfirmAction {
    enum Role { case normal, primary, destructive, cancel }
    var title: String
    var role: Role = .normal
    var action: () -> Void = {}
}

/// A confirm card: title, message and buttons. The cancel action answers Esc; the primary or
/// destructive one answers Return only when it isn't destructive.
struct PulseConfirmView: View {
    let title: String
    var message: String?
    let actions: [PulseConfirmAction]
    @Environment(\.pulseDismiss) private var dismiss

    var body: some View {
        PulseModalCard(width: 440) {
            VStack(alignment: .leading, spacing: 18) {
                PulseModalHeader(title: title, subtitle: message)
                PulseModalFooter(hint: nil) {
                    ForEach(Array(actions.enumerated()), id: \.offset) { _, item in
                        let button = Button(item.title) { item.action(); dismiss() }
                        switch item.role {
                        case .primary: button.buttonStyle(.pulsePrimary).keyboardShortcut(.defaultAction)
                        case .destructive: button.buttonStyle(.pulseDestructive)
                        case .cancel, .normal: button.buttonStyle(.pulse)
                        }
                    }
                }
            }
        }
    }
}

extension View {
    /// A Pulse confirmation in place of `.alert`.
    func pulseConfirm(_ title: String, isPresented: Binding<Bool>, message: String? = nil,
                      actions: [PulseConfirmAction]) -> some View {
        pulseSheet(isPresented: isPresented) {
            PulseConfirmView(title: title, message: message, actions: actions)
        }
    }
}

// MARK: - Popovers and dropdowns

extension View {
    /// Shows `content` in a Pulse popup below this view while `isPresented` is true.
    func pulsePopover<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        modifier(PulsePopoverModifier(isPresented: isPresented, popup: content))
    }
}

private struct PulsePopoverModifier<Popup: View>: ViewModifier {
    @Binding var isPresented: Bool
    var popup: () -> Popup
    @Environment(\.pulseOverlay) private var center
    @State private var id = UUID().uuidString
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .onChange(of: isPresented) { _, shown in
                guard let center else { return }
                if shown {
                    let binding = $isPresented
                    center.show(.init(id: id, kind: .popup, anchor: frame, content: AnyView(PulsePopupCard { popup() }),
                                      dismiss: { binding.wrappedValue = false }))
                } else {
                    center.hide(id)
                }
            }
            .onDisappear { center?.hide(id) }
    }
}

/// The surface of popovers, menus and dropdown lists.
struct PulsePopupCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .padding(padding)
            .background(Pulse.menu, in: shape)
            .overlay(shape.strokeBorder(Pulse.fieldLine, lineWidth: 1))
            .shadow(color: .black.opacity(0.55), radius: 24, y: 14)
    }
}

/// A dropdown in place of a menu-style `Picker`: shows the current choice, opens a Pulse list.
struct PulsePicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var width: CGFloat? = 220
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 8) {
                Text(options.first { $0.value == selection }?.title ?? "–")
                    .font(Pulse.body).foregroundStyle(Pulse.text).lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Pulse.text3)
            }
            .padding(.horizontal, 12)
            .frame(width: width, alignment: .leading)
            .frame(minHeight: 30)
            .background(hovered ? Pulse.hover : Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous)
                .strokeBorder(open ? Pulse.green : Pulse.fieldLine, lineWidth: open ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pulsePopover(isPresented: $open) {
            PulseChoiceList(options: options, selection: selection, width: width) { selection = $0; open = false }
        }
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(options.first { $0.value == selection }?.title ?? ""))
        .accessibilityHint(Text("Opens a list of choices"))
    }
}

private struct PulseChoiceList<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    let selection: Value
    var width: CGFloat?
    let choose: (Value) -> Void

    var body: some View {
        VStack(spacing: 1) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button { choose(option.value) } label: {
                    HStack {
                        Text(option.title).lineLimit(1)
                        Spacer(minLength: 12)
                        if option.value == selection {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Pulse.green)
                        }
                    }
                    .font(Pulse.body)
                    .foregroundStyle(Pulse.text)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PulseRowButtonStyle(radius: 6))
                .accessibilityAddTraits(option.value == selection ? .isSelected : [])
            }
        }
        .frame(width: width.map { $0 - 10 })
        .padding(-11)
    }
}

// MARK: - Context menus

/// One entry in a Pulse menu.
struct PulseMenuItem: Identifiable {
    enum Role { case normal, destructive }
    let id = UUID()
    var title: String = ""
    var symbol: String? = nil
    var shortcut: String? = nil
    var role: Role = .normal
    var isEnabled = true
    var isDivider = false
    var isChecked = false
    var children: [PulseMenuItem] = []
    var action: () -> Void = {}

    static var divider: PulseMenuItem { PulseMenuItem(isDivider: true) }
}

/// The menu panel: items with shortcuts, dividers, inline submenus that expand on click.
struct PulseMenuView: View {
    let items: [PulseMenuItem]
    @Environment(\.pulseDismiss) private var dismiss
    @State private var expanded: UUID?

    var body: some View {
        PulsePopupCard(padding: 5) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(items) { item in
                    if item.isDivider {
                        Rectangle().fill(Pulse.line).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6)
                    } else if !item.children.isEmpty {
                        row(item, trailing: expanded == item.id ? "chevron.down" : "chevron.right") {
                            withAnimation(.easeOut(duration: 0.15)) { expanded = expanded == item.id ? nil : item.id }
                        }
                        if expanded == item.id {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(item.children) { child in
                                    if child.isDivider {
                                        Rectangle().fill(Pulse.line).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6)
                                    } else {
                                        row(child, trailing: nil) { child.action(); dismiss() }
                                    }
                                }
                            }
                            .padding(.leading, 12)
                        }
                    } else {
                        row(item, trailing: nil) { item.action(); dismiss() }
                    }
                }
            }
            .frame(minWidth: 220)
        }
    }

    private func row(_ item: PulseMenuItem, trailing: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if item.isChecked {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Pulse.green).frame(width: 14)
                } else if let symbol = item.symbol {
                    Image(systemName: symbol).font(.system(size: 11)).frame(width: 14).foregroundStyle(item.role == .destructive ? Pulse.red : Pulse.text2)
                }
                Text(item.title).lineLimit(1)
                Spacer(minLength: 16)
                if let shortcut = item.shortcut { Text(shortcut).font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3) }
                if let trailing { Image(systemName: trailing).font(.system(size: 9, weight: .semibold)).foregroundStyle(Pulse.text3) }
            }
            .font(Pulse.small)
            .foregroundStyle(item.role == .destructive ? Pulse.red : Pulse.text)
            .padding(.horizontal, 9)
            .frame(minHeight: 27)
            .contentShape(Rectangle())
        }
        .buttonStyle(PulseRowButtonStyle(radius: 7))
        .disabled(!item.isEnabled)
        .opacity(item.isEnabled ? 1 : 0.4)
    }
}

extension View {
    /// A Pulse menu on right-click or Control-click. `items` is evaluated when the menu opens.
    func pulseContextMenu(onOpen: (() -> Void)? = nil, items: @escaping () -> [PulseMenuItem]) -> some View {
        modifier(PulseContextMenuModifier(onOpen: onOpen, items: items))
    }

    /// Opens a Pulse menu below this view when `isPresented` becomes true (for "More" and "+" buttons).
    func pulseMenu(isPresented: Binding<Bool>, items: @escaping () -> [PulseMenuItem]) -> some View {
        pulsePopover(isPresented: isPresented) { PulseMenuView(items: items()).padding(-16) }
    }
}

private struct PulseContextMenuModifier: ViewModifier {
    var onOpen: (() -> Void)?
    var items: () -> [PulseMenuItem]
    @Environment(\.pulseOverlay) private var center
    func body(content: Content) -> some View {
        content.overlay {
            SecondaryClickCatcher { point in
                // Never through a modal; and one context menu at a time (a shared id).
                guard let center, !center.hasModal else { return }
                let id = "pulse.context-menu"
                onOpen?()
                let entries = items()
                guard !entries.isEmpty else { return }
                center.show(.init(id: id, kind: .popup, anchor: CGRect(origin: point, size: .zero),
                                  content: AnyView(PulseMenuView(items: entries)), dismiss: {}))
            }
        }
    }
}

/// Catches right-clicks and Control-clicks only; every other event passes through to SwiftUI.
/// Reports the point in the window's global (top-left origin) space.
private struct SecondaryClickCatcher: NSViewRepresentable {
    let onClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.onClick = onClick }

    final class CatcherView: NSView {
        var onClick: ((CGPoint) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let secondary = event.type == .rightMouseDown || event.type == .rightMouseUp
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return secondary ? super.hitTest(point) : nil
        }

        override func rightMouseDown(with event: NSEvent) { report(event) }
        override func mouseDown(with event: NSEvent) { report(event) }

        private func report(_ event: NSEvent) {
            guard let window, let content = window.contentView else { return }
            let inContent = content.convert(event.locationInWindow, from: nil)
            onClick?(CGPoint(x: inContent.x, y: content.isFlipped ? inContent.y : content.bounds.height - inContent.y))
        }

        override var acceptsFirstResponder: Bool { false }
    }
}

// MARK: - Tooltips

extension View {
    /// A Pulse tooltip in place of `.help`: appears after a short hover, below the view. Also sets
    /// the accessibility hint.
    func pulseHelp(_ text: String) -> some View {
        modifier(PulseTooltipModifier(text: text))
    }

    /// A tooltip with the whole of a one-line name in `Pulse.body`, only when it doesn't fit.
    /// VoiceOver already reads the whole name, so it adds no hint.
    func pulseNameHelp(_ name: String) -> some View {
        modifier(PulseTooltipModifier(text: name, hint: "", isNeeded: { $0.width + 1 < Pulse.bodyWidth(of: name) }))
    }
}

private struct PulseTooltipModifier: ViewModifier {
    let text: String
    var hint: String?
    /// Asked when the pointer arrives, with the view's size.
    var isNeeded: (CGSize) -> Bool = { _ in true }
    @Environment(\.pulseOverlay) private var center
    @State private var id = UUID().uuidString
    @State private var frame: CGRect = .zero
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .onHover { inside in
                task?.cancel()
                guard let center, !text.isEmpty else { return }
                if inside {
                    guard isNeeded(frame.size) else { return }
                    task = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(650))
                        guard !Task.isCancelled else { return }
                        center.show(.init(id: id, kind: .tooltip, anchor: frame, content: AnyView(PulseTooltip(text: text)), dismiss: {}))
                    }
                } else {
                    center.hide(id)
                }
            }
            .simultaneousGesture(TapGesture().onEnded { task?.cancel(); center?.hide(id) })
            .onDisappear { task?.cancel(); center?.hide(id) }
            .accessibilityHint(Text(hint ?? text))
    }
}

private struct PulseTooltip: View {
    let text: String
    var body: some View {
        Text(text)
            .font(Pulse.font(11.5))
            .foregroundStyle(Pulse.text)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: 320, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Pulse.menu, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Pulse.fieldLine, lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
    }
}
