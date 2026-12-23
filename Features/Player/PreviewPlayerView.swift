import AVKit
import SwiftUI
import TorrentiaDomain

/// Collapsible preview player docked under the transfer list. Video renders in an
/// AVPlayerView; the Pulse transport bar sits under it.
struct PreviewPlayerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.self) private var environment

    var body: some View {
        if let session = app.player.session {
            let policy = VisualPolicy(environment: environment)
            VStack(spacing: 0) {
                Rectangle().fill(Pulse.line).frame(height: 1)
                if !app.player.isCollapsed {
                    ZStack {
                        PlayerSurface(player: session.player)
                            .background(Color.black, ignoresSafeAreaEdges: [])
                        if case .failed(let message) = session.state {
                            VStack(spacing: 8) {
                                Image(systemName: "film.stack").font(.system(size: 20, weight: .light))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .accessibilityHidden(true)
                                Text(String(localized: "Can’t preview yet")).font(Pulse.headline).foregroundStyle(.white)
                                Text(message).font(Pulse.small).foregroundStyle(.white.opacity(0.75))
                                    .multilineTextAlignment(.center).frame(maxWidth: 420)
                            }
                            .padding(20)
                            .accessibilityElement(children: .combine)
                        } else if case .buffering(let message) = session.state {
                            HStack(spacing: 8) {
                                Image(systemName: "hourglass").font(.system(size: 11)).accessibilityHidden(true)
                                Text(message).font(Pulse.small)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Color.black.opacity(0.6), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .frame(height: 260)
                    .clipped()
                    .transition(.opacity)
                }
                TransportControls(session: session, isCollapsed: app.player.isCollapsed,
                                  toggleCollapsed: { withAnimation(policy.animation()) { app.player.isCollapsed.toggle() } },
                                  close: { app.player.stop() })
            }
            .background(Pulse.card)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("previewPlayer")
        }
    }
}

/// Play/pause, a scrubber drawn as the file's pieces, time, buffer state and the window controls.
struct TransportControls: View {
    @Environment(AppModel.self) private var app
    let session: PlayerSession
    var isCollapsed = false
    var toggleCollapsed: () -> Void = {}
    var close: () -> Void = {}
    @State private var scrubbing: Double?
    @State private var pieces: [Bool] = []

    var body: some View {
        VStack(spacing: 9) {
            PieceScrubber(pieces: pieces,
                          fallbackProgress: session.fileProgress,
                          position: scrubbing ?? session.currentTime,
                          duration: session.duration,
                          onScrub: { scrubbing = $0 },
                          onCommit: { value in session.seek(to: value); scrubbing = nil })
            HStack(spacing: 12) {
                Button { session.togglePlayback() } label: {
                    Image(systemName: session.state == .playing ? "pause.fill" : "play.fill")
                }
                .buttonStyle(PulseIconButtonStyle(size: 30, tint: Pulse.text))
                .accessibilityLabel(session.state == .playing ? Text("Pause") : Text("Play"))

                Text(verbatim: "\(format(scrubbing ?? session.currentTime)) / \(format(session.duration))")
                    .font(Pulse.mono(11.5))
                    .foregroundStyle(Pulse.text)
                    .monospacedDigit()
                    .accessibilityLabel(Text("Time \(format(scrubbing ?? session.currentTime)) of \(format(session.duration))"))

                PulseChip(text: statusText, tint: statusTint, symbol: statusSymbol)

                Text(session.fileName)
                    .font(Pulse.small).foregroundStyle(Pulse.text2)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(String(localized: "\(TransferFormat.percent(session.fileProgress, fractionDigits: 0)) downloaded"))
                    .font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3)
                    .lineLimit(1)

                Button(action: toggleCollapsed) {
                    Image(systemName: isCollapsed ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(PulseIconButtonStyle(size: 26))
                .accessibilityLabel(isCollapsed ? Text("Expand player") : Text("Collapse player"))
                .pulseHelp(isCollapsed ? String(localized: "Show video") : String(localized: "Hide video"))

                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(PulseIconButtonStyle(size: 26))
                    .accessibilityLabel(Text("Close player"))
                    .pulseHelp(String(localized: "Close player"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .task(id: session.id) { await pollPieces() }
    }

    /// Which of the file's pieces are on disk, refreshed every second.
    private func pollPieces() async {
        let size = session.loader.fileSize
        guard size > 0 else { return }
        while !Task.isCancelled {
            if let range = await app.engine.pieceRange(session.torrentID, file: session.fileIndex, offset: 0, length: size),
               let map = await app.engine.pieceMap(session.torrentID) {
                let have = range.map { $0 < map.count && map.state(at: $0) == .have }
                if have != pieces { pieces = have }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private var statusText: String {
        switch session.state {
        case .preparing: String(localized: "Preparing")
        case .buffering: String(localized: "Buffering")
        case .ready: String(localized: "Paused")
        case .playing: session.fileProgress >= 1 ? String(localized: "Playing · fully downloaded") : String(localized: "Playing")
        case .failed: String(localized: "Unavailable")
        }
    }

    private var statusTint: Color? {
        switch session.state {
        case .playing: Pulse.green
        case .buffering, .preparing: Pulse.amber
        case .failed: Pulse.red
        case .ready: nil
        }
    }

    private var statusSymbol: String {
        switch session.state {
        case .playing: "play.fill"
        case .buffering, .preparing: "hourglass"
        case .failed: "exclamationmark.triangle.fill"
        case .ready: "pause.fill"
        }
    }

    private func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The scrubber: one dot per slice of the file. Played slices are white, downloaded ones indigo,
/// missing ones dim; a red line marks the playhead. Drag or click to seek.
private struct PieceScrubber: View {
    let pieces: [Bool]
    let fallbackProgress: Double
    let position: Double
    let duration: Double
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void
    @State private var hovered = false

    private let spacing: CGFloat = 7.2
    private let radius: CGFloat = 2.6

    var body: some View {
        let fraction = duration > 0 ? min(1, max(0, position / duration)) : 0
        GeometryReader { proxy in
            let width = proxy.size.width
            Canvas { context, size in
                let count = max(1, Int(size.width / spacing))
                let step = size.width / CGFloat(count)
                for i in 0..<count {
                    let center = (CGFloat(i) + 0.5) / CGFloat(count)
                    let played = duration > 0 && Double(center) <= fraction
                    let downloaded = isDownloaded(slice: i, of: count)
                    let color: Color = played ? Pulse.text : (downloaded ? Pulse.seeding : Pulse.line2)
                    let r = hovered ? radius * 1.12 : radius
                    let x = CGFloat(i) * step + step / 2
                    context.fill(Path(ellipseIn: CGRect(x: x - r, y: size.height / 2 - r, width: r * 2, height: r * 2)), with: .color(color))
                }
                if duration > 0 {
                    let x = min(size.width - 1, max(0, size.width * fraction - 1))
                    context.fill(Path(roundedRect: CGRect(x: x, y: 0, width: 2, height: size.height), cornerRadius: 1), with: .color(Pulse.red))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    guard duration > 0 else { return }
                    onScrub(Double(min(1, max(0, g.location.x / max(1, width)))) * duration)
                }
                .onEnded { g in
                    guard duration > 0 else { return }
                    onCommit(Double(min(1, max(0, g.location.x / max(1, width)))) * duration)
                })
            .onHover { hovered = $0 }
        }
        .frame(height: 16)
        .animation(.easeOut(duration: 0.12), value: hovered)
        .accessibilityElement()
        .accessibilityLabel(Text("Playback position"))
        .accessibilityValue(Text("\(Int(fraction * 100)) percent"))
        .accessibilityAdjustableAction { direction in
            guard duration > 0 else { return }
            switch direction {
            case .increment: onCommit(min(duration, position + 10))
            case .decrement: onCommit(max(0, position - 10))
            @unknown default: break
            }
        }
    }

    /// A slice counts as downloaded when every piece it covers is on disk. Without a piece map,
    /// nothing is shown as downloaded rather than guessing.
    private func isDownloaded(slice: Int, of count: Int) -> Bool {
        guard !pieces.isEmpty else { return fallbackProgress >= 1 }
        let lower = slice * pieces.count / count
        let upper = max(lower + 1, (slice + 1) * pieces.count / count)
        return pieces[lower..<min(upper, pieces.count)].allSatisfy { $0 }
    }
}

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
