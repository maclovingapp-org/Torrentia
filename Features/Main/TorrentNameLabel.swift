import SwiftUI
import TorrentiaDomain

/// The torrent's name in the details screen. Up to four lines show in place, which fits almost
/// every name; a longer one gets a button that opens the whole name.
struct TorrentNameLabel: View {
    static let lineLimit = 4

    let row: TorrentRow
    let name: String
    @Environment(AppModel.self) private var app
    @State private var showFull = false
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var isTruncated: Bool { fullHeight > shownHeight + 1 }

    var body: some View {
        VStack(spacing: 6) {
            text
                .lineLimit(Self.lineLimit)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                .background(alignment: .top) {
                    // The same text with no limit, only measured.
                    text
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        .hidden()
                        .accessibilityHidden(true)
                }
                .accessibilityIdentifier("focus.name")
                .pulseContextMenu { menuItems }
            if isTruncated {
                Button(String(localized: "Show Full Name")) { showFull.toggle() }
                    .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                    .accessibilityIdentifier("focus.fullName")
                    .pulsePopover(isPresented: $showFull) { fullName }
            }
        }
        .frame(maxWidth: .infinity)
        .onChange(of: row.id) { showFull = false }
    }

    private var text: some View {
        Text(name)
            .font(Pulse.font(13.5))
            .foregroundStyle(Pulse.text)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    private var fullName: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(name)
                .font(Pulse.body)
                .foregroundStyle(Pulse.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button(String(localized: "Copy Name")) { app.copyNames([row.id]); showFull = false }
                .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
        }
        .frame(width: 420, alignment: .leading)
    }

    private var menuItems: [PulseMenuItem] {
        [PulseMenuItem(title: String(localized: "Copy Name"), symbol: "doc.on.doc") { app.copyNames([row.id]) },
         PulseMenuItem(title: String(localized: "Rename…"), symbol: "pencil", isEnabled: row.snapshot.hasMetadata) {
             app.presentedSheet = .renameTorrent(row.id)
         }]
    }
}
