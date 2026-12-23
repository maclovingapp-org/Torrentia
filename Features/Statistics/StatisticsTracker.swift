import Foundation
import Observation
import SwiftUI
import TorrentiaDomain
import TorrentiaPersistence

/// Totals across every session (Transmission's "cumulative" statistics), kept in the
/// library database and saved every half minute and when Torrentia quits.
struct AllTimeStatistics: Equatable, Sendable {
    var downloaded: Int64 = 0
    var uploaded: Int64 = 0
    var secondsActive: Int64 = 0
    var sessions: Int64 = 0
    var torrentsAdded: Int64 = 0
    /// When counting started (first launch with 2.5, or the last reset).
    var since: Date?

    var ratio: Double? { downloaded > 0 ? Double(uploaded) / Double(downloaded) : nil }
}

@MainActor @Observable
final class StatisticsTracker {
    @ObservationIgnored unowned let app: AppModel
    private(set) var allTime = AllTimeStatistics()
    @ObservationIgnored private var baseline: (down: Int64, up: Int64)?
    @ObservationIgnored private var pending = AllTimeStatistics()
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var lastFlush = Date()

    private enum Key {
        static let downloaded = "allTime.downloaded", uploaded = "allTime.uploaded", seconds = "allTime.seconds"
        static let sessions = "allTime.sessions", added = "allTime.added", since = "allTime.since"
    }

    init(app: AppModel) { self.app = app }

    /// Loads the totals and counts this launch as a session.
    func start() async {
        let db = app.library
        if (try? await db.stat(Key.since)) ?? 0 == 0 { try? await db.setStat(Key.since, Int64(Date().timeIntervalSince1970)) }
        try? await db.addToStat(Key.sessions, 1)
        allTime = await load()
        lastTick = Date(); lastFlush = Date()
    }

    private func load() async -> AllTimeStatistics {
        let db = app.library
        var s = AllTimeStatistics()
        s.downloaded = (try? await db.stat(Key.downloaded)) ?? 0
        s.uploaded = (try? await db.stat(Key.uploaded)) ?? 0
        s.secondsActive = (try? await db.stat(Key.seconds)) ?? 0
        s.sessions = (try? await db.stat(Key.sessions)) ?? 0
        s.torrentsAdded = (try? await db.stat(Key.added)) ?? 0
        let since = (try? await db.stat(Key.since)) ?? 0
        s.since = since > 0 ? Date(timeIntervalSince1970: TimeInterval(since)) : nil
        return s
    }

    /// Called with each session update: adds what moved since the last one.
    func sessionUpdated(_ session: SessionSnapshot, now: Date = Date()) {
        let delta = StatisticsMath.delta(previous: baseline, current: (session.sessionDownloaded, session.sessionUploaded))
        baseline = (session.sessionDownloaded, session.sessionUploaded)
        let seconds = Int64(max(0, min(60, now.timeIntervalSince(lastTick))))
        lastTick = now
        guard delta.down > 0 || delta.up > 0 || seconds > 0 else { return }
        pending.downloaded += delta.down; pending.uploaded += delta.up; pending.secondsActive += seconds
        allTime.downloaded += delta.down; allTime.uploaded += delta.up; allTime.secondsActive += seconds
        if now.timeIntervalSince(lastFlush) >= 30 { Task { await flush() } }
    }

    func torrentAdded() {
        allTime.torrentsAdded += 1
        pending.torrentsAdded += 1
    }

    func flush() async {
        let p = pending
        pending = AllTimeStatistics()
        lastFlush = Date()
        let db = app.library
        try? await db.addToStat(Key.downloaded, p.downloaded)
        try? await db.addToStat(Key.uploaded, p.uploaded)
        try? await db.addToStat(Key.seconds, p.secondsActive)
        try? await db.addToStat(Key.added, p.torrentsAdded)
    }

    func reset() {
        pending = AllTimeStatistics()
        allTime = AllTimeStatistics(sessions: 1, since: Date())
        let db = app.library
        Task {
            for key in [Key.downloaded, Key.uploaded, Key.seconds, Key.added] { try? await db.setStat(key, 0) }
            try? await db.setStat(Key.sessions, 1)
            try? await db.setStat(Key.since, Int64(Date().timeIntervalSince1970))
        }
    }
}


/// Totals across every session, with a reset that asks first.
struct AllTimeStatisticsCard: View {
    @Environment(AppModel.self) private var app
    @State private var confirmingReset = false

    var body: some View {
        let s = app.statistics.allTime
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(localized: "All time")).pulseLabelStyle().accessibilityAddTraits(.isHeader)
                if let since = s.since {
                    Text(String(localized: "since \(since.formatted(date: .abbreviated, time: .omitted))"))
                        .font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3)
                }
                Spacer()
                if confirmingReset {
                    Text(String(localized: "Reset all-time totals?")).font(Pulse.small).foregroundStyle(Pulse.text2)
                    Button(String(localized: "Cancel")) { confirmingReset = false }
                        .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                    Button(String(localized: "Reset")) { app.statistics.reset(); confirmingReset = false }
                        .buttonStyle(PulseButtonStyle(kind: .destructive, compact: true))
                } else {
                    Button(String(localized: "Reset…")) { confirmingReset = true }
                        .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                        .accessibilityIdentifier("activity.resetAllTime")
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                GridRow {
                    figure(String(localized: "Downloaded"), TransferFormat.bytes(s.downloaded))
                    figure(String(localized: "Uploaded"), TransferFormat.bytes(s.uploaded))
                    figure(String(localized: "Ratio"), s.ratio.map { TransferFormat.ratio($0) } ?? "–")
                }
                GridRow {
                    figure(String(localized: "Time running"), Duration.seconds(s.secondsActive).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2)))
                    figure(String(localized: "Torrents added"), "\(s.torrentsAdded)")
                    figure(String(localized: "Launches"), "\(s.sessions)")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pulseCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("activity.allTime")
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).pulseLabelStyle()
            Text(value).font(Pulse.mono(15, .medium)).foregroundStyle(Pulse.text).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
