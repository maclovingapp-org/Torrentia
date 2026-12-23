import Foundation
import Observation
import SwiftUI
import TorrentiaDomain

/// Places peers on the swarm globe using the bundled offline country database. Nothing leaves
/// the Mac: lookups read `PeerCountries.bin` (DB-IP Lite Country, CC BY 4.0), loaded once in the
/// background the first time a globe asks.
@MainActor @Observable
final class PeerLocator {
    static let shared = PeerLocator()

    private(set) var database: PeerLocationDatabase?
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var failed = false

    /// Starts loading the database if it isn't loaded yet. Cheap to call often.
    func prepare() {
        guard database == nil, !loading, !failed else { return }
        loading = true
        Task.detached(priority: .utility) {
            let db = Bundle.main.url(forResource: "PeerCountries", withExtension: "bin")
                .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
                .flatMap(PeerLocationDatabase.init(data:))
            await MainActor.run {
                self.database = db
                self.loading = false
                self.failed = db == nil   // a missing or damaged file isn't re-read on every redraw
            }
        }
    }

    /// Globe points for these peers: each at its country's label point, nudged by a stable
    /// per-peer offset so a crowd from one country spreads out instead of stacking.
    /// `byDirection` colours peers by who connected (green: they connected in, indigo: you connected
    /// out) instead of by traffic, for Network Health.
    func place(_ peers: [PeerSnapshot], byDirection: Bool = false) -> [GlobePeer] {
        prepare()
        guard let database else { return [] }
        return peers.compactMap { peer in
            guard let country = database.country(for: peer.endpoint) else { return nil }
            let (dLat, dLon) = Self.spread(peer.endpoint)
            let name = Locale.current.localizedString(forRegionCode: country.code) ?? country.code
            var detail = peer.client
            if peer.downloadRate > 0 { detail += " · ↓ " + TransferFormat.speed(peer.downloadRate) }
            if peer.uploadRate > 0 { detail += " · ↑ " + TransferFormat.speed(peer.uploadRate) }
            return GlobePeer(id: peer.endpoint,
                             latitude: max(-85, min(85, country.latitude + dLat)),
                             longitude: country.longitude + dLon,
                             title: name, detail: detail,
                             receiving: byDirection ? peer.isIncoming : peer.downloadRate > 0,
                             sending: byDirection ? !peer.isIncoming : peer.uploadRate > 0)
        }
    }

    /// A deterministic offset of up to about 1.6° from the endpoint text (FNV-1a).
    private static func spread(_ text: String) -> (Double, Double) {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        let a = Double(hash & 0xFFFF) / 65535, b = Double((hash >> 16) & 0xFFFF) / 65535
        return ((a - 0.5) * 3.2, (b - 0.5) * 3.2)
    }

    /// The credit DB-IP's licence asks for wherever its data is shown.
    static let attribution = "IP Geolocation by DB-IP"
    static let attributionURL = URL(string: "https://db-ip.com")!
}

/// Peers across the busiest torrents, for the home and Network Health globes. Polls a few active
/// torrents every few seconds while the window is visible; nothing runs when idle.
@MainActor @Observable
final class SwarmPeers {
    private(set) var peers: [PeerSnapshot] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var only: TorrentID?

    /// Polls the busiest `torrents`, or just `only` when given (the details screen's globe).
    func start(app: AppModel, torrents: Int = 6, only: TorrentID? = nil) {
        task?.cancel()
        // Another torrent's peers don't stay on the globe until the first poll answers.
        if only != self.only { self.only = only; if !peers.isEmpty { peers = [] } }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if app.isWindowVisible {
                    let candidates = only.map { id in app.store.rows[id].map { [$0] } ?? [] } ?? Array(app.store.rows.values)
                    let active = candidates
                        .filter { $0.snapshot.connectedPeers > 0 }
                        .sorted { ($0.snapshot.downloadRate + $0.snapshot.uploadRate, $0.snapshot.connectedPeers)
                                > ($1.snapshot.downloadRate + $1.snapshot.uploadRate, $1.snapshot.connectedPeers) }
                        .prefix(torrents)
                    var all: [PeerSnapshot] = []
                    for row in active { all += await app.engine.peers(row.id) ?? [] }
                    guard !Task.isCancelled else { return }
                    // One dot per endpoint, keeping its busiest entry.
                    var seen: [String: PeerSnapshot] = [:]
                    for peer in all where (seen[peer.endpoint].map { $0.downloadRate + $0.uploadRate } ?? -1) < peer.downloadRate + peer.uploadRate {
                        seen[peer.endpoint] = peer
                    }
                    let next = Array(seen.values).sorted { $0.endpoint < $1.endpoint }
                    if next != self.peers { self.peers = next }
                }
                // Soon again while nothing is connected yet (right after launch), then every 4 s.
                let wait: Double = !app.isWindowVisible ? 15 : (self.peers.isEmpty ? 1.5 : 4)
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(0.5))
            }
        }
    }

    func stop() { task?.cancel(); task = nil }
}

/// The small credit line under a globe that shows located peers.
struct PeerLocationCredit: View {
    @State private var hovered = false
    var body: some View {
        Link(destination: PeerLocator.attributionURL) {
            Text(PeerLocator.attribution).font(Pulse.font(10)).foregroundStyle(hovered ? Pulse.text2 : Pulse.text3).underline(hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pulseHelp(String(localized: "Countries come from a database inside Torrentia. No address is looked up online."))
    }
}
