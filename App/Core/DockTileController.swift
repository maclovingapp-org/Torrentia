import AppKit
import TorrentiaDomain

/// Shows the session's download and upload speeds on the Dock icon: two small capsules over
/// the app icon, each only while that direction is moving. Idle shows the plain icon.
///
/// The Dock redraws only when the displayed (rounded) values change, at most once a second.
@MainActor
final class DockTileController {
    /// Rates below this are treated as idle so the tile doesn't flicker with protocol chatter.
    static let threshold: Int64 = 1_024

    private let tile = NSApp.dockTile
    private let view = DockSpeedTileView()
    private var shown: (down: String?, up: String?) = (nil, nil)
    private var lastDraw = Date.distantPast

    func update(download: Int64, upload: Int64, enabled: Bool) {
        guard enabled else { reset(); return }
        let down = download >= Self.threshold ? TransferFormat.compactSpeed(download) : nil
        let up = upload >= Self.threshold ? TransferFormat.compactSpeed(upload) : nil
        guard down != shown.down || up != shown.up else { return }
        // Going idle is shown immediately; value changes are limited to one redraw a second.
        if down != nil || up != nil, Date().timeIntervalSince(lastDraw) < 1 { return }
        shown = (down, up)
        lastDraw = Date()
        if down == nil && up == nil {
            tile.contentView = nil
        } else {
            view.download = down
            view.upload = up
            view.frame = NSRect(origin: .zero, size: tile.size)
            view.needsDisplay = true
            if tile.contentView !== view { tile.contentView = view }
        }
        tile.display()
    }

    /// Downloads finished while Torrentia was in the background, shown as the Dock badge
    /// until the app is next brought forward.
    private(set) var finishedCount = 0

    func noteFinished(enabled: Bool, appIsActive: Bool) {
        guard enabled, !appIsActive else { return }
        finishedCount += 1
        tile.badgeLabel = String(finishedCount)
    }

    func clearFinished() {
        guard finishedCount > 0 || tile.badgeLabel != nil else { return }
        finishedCount = 0
        tile.badgeLabel = nil
    }

    func reset() {
        guard shown.down != nil || shown.up != nil || tile.contentView != nil else { return }
        shown = (nil, nil)
        tile.contentView = nil
        tile.display()
    }
}

/// Draws the app icon with speed capsules along the bottom edge.
final class DockSpeedTileView: NSView {
    var download: String?
    var upload: String?

    /// The icon compiled into this bundle. `NSApp.applicationIconImage` can come from a stale
    /// system icon cache after the icon changes, so the bundle's own file is preferred.
    private static let icon: NSImage? = Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage

    override func draw(_ dirtyRect: NSRect) {
        Self.icon?.draw(in: bounds)
        let capsules: [(String, NSColor)] = [
            download.map { ("↓ " + $0, NSColor.controlAccentColor) },
            upload.map { ("↑ " + $0, NSColor.systemGreen) },
        ].compactMap { $0 }
        guard !capsules.isEmpty else { return }

        let side = min(bounds.width, bounds.height)
        let height = side * 0.24
        let gap = side * 0.03
        let font = NSFont.systemFont(ofSize: side * 0.165, weight: .bold)
        let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: font.pointSize) } ?? font
        let attributes: [NSAttributedString.Key: Any] = [.font: rounded, .foregroundColor: NSColor.white]

        // Stack from the bottom: upload lowest, download above it.
        var y = bounds.minY + side * 0.02
        for (text, color) in capsules.reversed() {
            let string = NSAttributedString(string: text, attributes: attributes)
            let textSize = string.size()
            let width = min(bounds.width, textSize.width + height * 0.9)
            let rect = NSRect(x: bounds.midX - width / 2, y: y, width: width, height: height)
            let path = NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = side * 0.02
            shadow.shadowOffset = NSSize(width: 0, height: -side * 0.006)
            shadow.set()
            color.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSColor.white.withAlphaComponent(0.25).setStroke()
            path.lineWidth = max(1, side * 0.008)
            path.stroke()
            string.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
            y += height + gap
        }
    }
}
