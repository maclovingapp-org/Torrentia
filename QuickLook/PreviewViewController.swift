import AppKit
import CoreText
import QuickLookUI
import SwiftUI
import TorrentiaDomain

/// Finder's Quick Look preview of a .torrent file: name, size, files, trackers and details,
/// drawn in Torrentia's own look. Read-only; it never adds or downloads anything.
final class PreviewViewController: NSViewController, QLPreviewingController {
    override var nibName: NSNib.Name? { nil }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    }

    func preparePreviewOfFile(at url: URL) async throws {
        QuickLookFonts.register()
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let summary = try TorrentFileSummary.parse(data)
        await MainActor.run {
            let host = NSHostingView(rootView: TorrentPreview(summary: summary))
            host.frame = view.bounds
            host.autoresizingMask = [.width, .height]
            view.subviews.forEach { $0.removeFromSuperview() }
            view.addSubview(host)
            preferredContentSize = NSSize(width: 640, height: 480)
        }
    }
}

/// Torrentia's fonts, bundled with the extension and registered for this process only.
enum QuickLookFonts {
    nonisolated(unsafe) private static var done = false
    static func register() {
        guard !done else { return }
        done = true
        for name in ["Sora-Variable", "JetBrainsMono-Variable"] {
            if let url = Bundle(for: PreviewViewController.self).url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
}

private enum Look {
    static let background = Color(red: 0x09 / 255, green: 0x10 / 255, blue: 0x29 / 255)
    static let card = Color(red: 0x0B / 255, green: 0x13 / 255, blue: 0x30 / 255)
    static let line = Color(red: 0x10 / 255, green: 0x1D / 255, blue: 0x4A / 255)
    static let text = Color(red: 0xEE / 255, green: 0xF1 / 255, blue: 0xFA / 255)
    static let text2 = Color(red: 0xC8 / 255, green: 0xCE / 255, blue: 0xDE / 255)
    static let text3 = Color(red: 0x97 / 255, green: 0xA0 / 255, blue: 0xBA / 255)
    static func sora(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .custom("Sora", size: size).weight(weight) }
    static func mono(_ size: CGFloat) -> Font { .custom("JetBrains Mono", size: size) }
}

struct TorrentPreview: View {
    let summary: TorrentFileSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(summary.name).font(Look.sora(20, .semibold)).foregroundStyle(Look.text).lineLimit(2)
                Text(subtitle).font(Look.mono(12)).foregroundStyle(Look.text3)
            }
            HStack(alignment: .top, spacing: 12) {
                section(title: "FILES", count: summary.files.count) {
                    ForEach(Array(summary.files.prefix(200).enumerated()), id: \.offset) { _, file in
                        HStack(spacing: 8) {
                            Text(displayPath(file.path)).font(Look.sora(12)).foregroundStyle(Look.text2).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                                .font(Look.mono(11.5)).foregroundStyle(Look.text3)
                        }
                    }
                    if summary.files.count > 200 {
                        Text("and \(summary.files.count - 200) more").font(Look.sora(12)).foregroundStyle(Look.text3)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    section(title: "TRACKERS", count: summary.trackers.count) {
                        if summary.trackers.isEmpty {
                            Text(summary.isPrivate ? "None" : "None. Finds peers through DHT.").font(Look.sora(12)).foregroundStyle(Look.text3)
                        }
                        ForEach(summary.trackers.prefix(30), id: \.self) { t in
                            Text(URL(string: t)?.host() ?? t).font(Look.mono(11.5)).foregroundStyle(Look.text2).lineLimit(1)
                        }
                    }
                    section(title: "DETAILS", count: nil) {
                        detail("Format", summary.version == "v1" ? "BitTorrent v1" : (summary.version == "v2" ? "BitTorrent v2" : "Hybrid v1 + v2"))
                        if let p = summary.pieceLength { detail("Piece size", ByteCountFormatter.string(fromByteCount: p, countStyle: .memory)) }
                        if let d = summary.creationDate { detail("Created", d.formatted(date: .abbreviated, time: .omitted)) }
                        if let c = summary.createdBy, !c.isEmpty { detail("Made with", c) }
                        if !summary.webSeeds.isEmpty { detail("Web seeds", "\(summary.webSeeds.count)") }
                        if let h = summary.infoHashV1 { detail("Info hash", String(h.prefix(16)) + "…") }
                        if let c = summary.comment, !c.isEmpty {
                            Text(c).font(Look.sora(12)).foregroundStyle(Look.text2).lineLimit(4).padding(.top, 2)
                        }
                    }
                }
                .frame(width: 230)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Look.background)
        .environment(\.colorScheme, .dark)
    }

    private var subtitle: String {
        let size = ByteCountFormatter.string(fromByteCount: summary.totalSize, countStyle: .file)
        let files = summary.files.count == 1 ? "1 file" : "\(summary.files.count) files"
        return [size, files, summary.isPrivate ? "Private" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private func displayPath(_ path: String) -> String {
        summary.files.count > 1 ? String(path.drop(while: { $0 != "/" }).dropFirst()) : path
    }

    private func section<Content: View>(title: String, count: Int?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title).font(Look.mono(10.5)).tracking(1.2).foregroundStyle(Look.text3)
                if let count { Text("\(count)").font(Look.mono(10.5)).foregroundStyle(Look.text3) }
            }
            ScrollView { VStack(alignment: .leading, spacing: 6) { content() }.frame(maxWidth: .infinity, alignment: .leading) }
                .scrollIndicators(.never)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Look.line, lineWidth: 1))
    }

    private func detail(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).font(Look.sora(12)).foregroundStyle(Look.text3)
            Spacer(minLength: 8)
            Text(value).font(Look.mono(11.5)).foregroundStyle(Look.text2).lineLimit(1)
        }
    }
}
