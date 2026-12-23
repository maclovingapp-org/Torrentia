import SwiftUI
import TorrentiaDomain

/// Semantic presentation for torrent states. Every state pairs a colour with a symbol and a
/// text label, so status is never conveyed by colour alone.
struct StateStyle {
    let title: String
    let symbol: String
    let tint: Color

    init(_ snapshot: TorrentSnapshot, stalled: Bool = false) {
        switch snapshot.activity {
        case .downloading where stalled:
            title = String(localized: "Stalled"); symbol = "hourglass"; tint = Pulse.amber
        case .downloading:
            title = String(localized: "Downloading"); symbol = "arrow.down.circle.fill"; tint = Pulse.downloading
        case .downloadingMetadata:
            title = String(localized: "Fetching metadata"); symbol = "magnifyingglass.circle.fill"; tint = Pulse.metadata
        case .seeding:
            title = String(localized: "Seeding"); symbol = "arrow.up.circle.fill"; tint = Pulse.seeding
        case .finished:
            title = String(localized: "Finished"); symbol = "checkmark.circle.fill"; tint = Pulse.green
        case .paused:
            title = snapshot.progress >= 1 ? String(localized: "Completed") : String(localized: "Paused")
            symbol = snapshot.progress >= 1 ? "checkmark.circle" : "pause.circle.fill"
            tint = snapshot.progress >= 1 ? Pulse.green : Pulse.paused
        case .queued:
            title = String(localized: "Queued"); symbol = "clock.fill"; tint = Pulse.paused
        case .checkingFiles, .checkingResumeData:
            title = String(localized: "Verifying"); symbol = "checkmark.shield.fill"; tint = Pulse.amber
        case .movingStorage:
            title = String(localized: "Moving"); symbol = "folder.fill.badge.gearshape"; tint = Pulse.seeding
        case .error:
            title = String(localized: "Error"); symbol = "exclamationmark.triangle.fill"; tint = Pulse.red
        }
    }

    /// Progress bar colour: the bar is secondary information, so paused states stay neutral.
    var barTint: Color { tint }
}

extension LabelColor {
    var color: Color {
        switch self {
        case .gray: .gray
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .mint: .mint
        case .teal: .teal
        case .cyan: .cyan
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .brown: .brown
        }
    }
}

extension SecurityFinding.Severity {
    var tint: Color {
        switch self {
        case .info: Pulse.text2
        case .caution: Pulse.amber
        case .warning: Pulse.amber
        case .critical: Pulse.red
        }
    }
}

/// Short human status line for a torrent row ("45% of 1.2 GB · 3 of 12 peers · 5m left").
enum StatusText {
    static func detail(_ s: TorrentSnapshot, stalled: Bool) -> String {
        var parts: [String] = []
        switch s.activity {
        case .downloadingMetadata:
            parts.append(String(localized: "Fetching metadata · \(TransferFormat.peers(s.connectedPeers))"))
        case .downloading:
            parts.append(String(localized: "\(TransferFormat.bytes(s.wantedDoneBytes)) of \(TransferFormat.bytes(s.wantedBytes))"))
            parts.append(TransferFormat.peers(s.connectedPeers))
            if let eta = s.eta { parts.append(String(localized: "\(TransferFormat.eta(eta)) left")) }
            else if stalled { parts.append(String(localized: "no data for a while")) }
        case .seeding, .finished:
            parts.append(TransferFormat.bytes(s.wantedBytes))
            parts.append(String(localized: "ratio \(TransferFormat.ratio(s.ratio))"))
            if s.connectedPeers > 0 { parts.append(TransferFormat.peers(s.connectedPeers)) }
        case .checkingFiles, .checkingResumeData:
            parts.append(String(localized: "Verifying \(TransferFormat.percent(s.progress))"))
        case .error:
            parts.append(s.errorMessage ?? String(localized: "Unknown error"))
        case .paused, .queued, .movingStorage:
            if s.hasMetadata {
                parts.append(String(localized: "\(TransferFormat.bytes(s.wantedDoneBytes)) of \(TransferFormat.bytes(s.wantedBytes))"))
            } else {
                parts.append(String(localized: "Waiting for metadata"))
            }
        }
        return parts.joined(separator: " · ")
    }
}
