import AppKit
import CoreText
import SwiftUI

// Pulse: Torrentia's own look. Every colour, font and size the custom controls use lives here, so
// screens never reach for system styles. Torrentia is dark only (owner decision, 2026-11-13), so
// each token has a single value. Surfaces are a deep navy built on #091029 (owner decision, 2026-11-15).

enum Pulse {
    // MARK: Colour

    static func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
    }

    /// Window background. Every other surface is this navy made a little brighter, so changing it
    /// here carries through cards, fields, menus and lines.
    static let backgroundHex: UInt32 = 0x091029
    static let background = Color(nsColor: hex(backgroundHex))
    /// The background with each channel scaled by `factor`: same hue, a step lighter.
    static func surface(_ factor: CGFloat) -> Color {
        let c = hex(backgroundHex)
        return Color(nsColor: NSColor(srgbRed: min(1, c.redComponent * factor), green: min(1, c.greenComponent * factor),
                                      blue: min(1, c.blueComponent * factor), alpha: 1))
    }
    /// Cards and panels.
    static let card = surface(1.18)
    /// Raised surfaces inside cards: fields, segmented tracks, menus.
    static let field = surface(1.45)
    static let menu = surface(1.25)
    static let line = surface(1.8)
    static let line2 = surface(2.25)
    static let fieldLine = surface(2.1)
    /// Text: primary, secondary, tertiary. Secondary and tertiary pass WCAG AA on cards.
    static let text = Color(nsColor: hex(0xF6F6F8))
    static let text2 = Color(nsColor: hex(0xC8CEDE))
    static let text3 = Color(nsColor: hex(0x97A0BA))
    /// Soft washes for hover and selection.
    static let hover = Color(nsColor: NSColor.white.withAlphaComponent(0.06))
    static let pressed = Color(nsColor: NSColor.white.withAlphaComponent(0.11))
    /// The background's stars, the soft lavender white of the app icon's.
    static let star = Color(nsColor: hex(0xD8DCF0))

    /// State colours. Colour never carries meaning alone: every use comes with a word or symbol.
    static let downloading = Color(nsColor: hex(0xE05AA6))
    static let seeding = Color(nsColor: hex(0x7B82FF))
    /// Green: "on", done, data coming in.
    static let green = Color(nsColor: hex(0x2DE39B))
    static let upload = Color(nsColor: hex(0x8B93FF))
    static let metadata = Color(nsColor: hex(0xB59CFF))
    /// Amber: warnings that need a look but aren't failures.
    static let amber = Color(nsColor: hex(0xFFB020))
    /// Red: failures, and actions that remove or delete.
    static let red = Color(nsColor: hex(0xFF4D5E))
    static let paused = Color(nsColor: hex(0x6C7592))

    /// Text on a green or red fill.
    static let onAccent = Color(nsColor: hex(0x091029))

    // MARK: Shape

    /// Corner radii, matching macOS: windows 16, sheets 16, cards 14, fields and menus 8.
    enum Radius {
        static let sheet: CGFloat = 16
        static let card: CGFloat = 14
        static let stateCard: CGFloat = 20
        static let field: CGFloat = 8
        static let row: CGFloat = 6
    }

    // MARK: Type

    /// Interface text in Sora. Sizes follow the user's text size through `relativeTo`.
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        Font.custom("Sora", size: size, relativeTo: style).weight(weight)
    }

    /// Numbers in columns, labels, shortcuts: JetBrains Mono.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        Font.custom("JetBrains Mono", size: size, relativeTo: style).weight(weight)
    }

    static let title = font(18, .regular, relativeTo: .title3)
    static let headline = font(15, .medium, relativeTo: .headline)
    static let body = font(13, .regular, relativeTo: .body)
    static let small = font(12, .regular, relativeTo: .subheadline)
    static let caption = font(11, .regular, relativeTo: .caption)
    /// Small uppercase labels ("SAVE TO", column headers).
    static let label = mono(10, .medium, relativeTo: .caption2)

    /// How wide `text` is on one line in `body`.
    @MainActor static func bodyWidth(of text: String) -> CGFloat {
        let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: "Sora"]), size: 13) ?? .systemFont(ofSize: 13)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// Registers the bundled fonts once, before any window draws.
    static func registerFonts() {
        for name in ["Sora-Variable", "JetBrainsMono-Variable"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension View {
    /// Uppercase label text: JetBrains Mono, letter-spaced, tertiary.
    func pulseLabelStyle() -> some View {
        font(Pulse.label).tracking(1.1).textCase(.uppercase).foregroundStyle(Pulse.text3)
    }

    /// A Pulse card: the card fill, a hairline edge and a 14-point corner.
    func pulseCard(radius: CGFloat = Pulse.Radius.card, padding: CGFloat? = nil) -> some View {
        modifier(PulseCardModifier(radius: radius, padding: padding))
    }

    /// The starry window background.
    func pulseBackground() -> some View {
        background {
            ZStack {
                Pulse.background
                PulseStarfield().allowsHitTesting(false)
            }
            .ignoresSafeArea()
        }
    }
}

struct PulseCardModifier: ViewModifier {
    var radius: CGFloat
    var padding: CGFloat?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .padding(padding ?? 0)
            .background(Pulse.card, in: shape)
            .overlay(shape.strokeBorder(Pulse.line, lineWidth: 1))
            .clipShape(shape)
    }
}

/// Scattered stars like the app icon's: small soft dots in three sizes with lots of sky between
/// them. Each 64-point cell holds at most one star, placed by a hash of the cell, so the sky is the
/// same on every launch and stars stay put when the window changes size.
struct PulseStarfield: View {
    static let cell: CGFloat = 64

    var body: some View {
        Canvas { context, size in
            let cell = Self.cell
            for row in 0...Int(size.height / cell) {
                for column in 0...Int(size.width / cell) {
                    var h = UInt64(bitPattern: Int64(row &* 73_856_093 ^ column &* 19_349_663)) &+ 0x9E37_79B9_7F4A_7C15
                    func next() -> Double {
                        h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
                        h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
                        h ^= h >> 31
                        return Double(h % 10_000) / 10_000
                    }
                    guard next() < 0.3 else { continue }
                    let x = (CGFloat(column) + 0.1 + 0.8 * next()) * cell
                    let y = (CGFloat(row) + 0.1 + 0.8 * next()) * cell
                    let pick = next()
                    let radius: CGFloat = pick < 0.55 ? 1.0 : (pick < 0.88 ? 1.4 : 1.9)
                    let opacity = 0.35 + 0.4 * next()
                    context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                                 with: .color(Pulse.star.opacity(opacity)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
