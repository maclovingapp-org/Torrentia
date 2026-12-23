import SwiftUI
import TorrentiaDomain

/// Per-torrent behaviour: limits, peers, download order, queue, seeding limits and grouping.
struct OptionsPane: View {
    @Environment(AppModel.self) private var app
    let row: TorrentRow
    @State private var downloadLimit = 0
    @State private var uploadLimit = 0
    @State private var connections = 0
    @State private var uploads = 0
    @State private var overrideLimits = false
    @State private var limits = SeedingLimits()
    @State private var loadedFor: TorrentID?

    var body: some View {
        let s = row.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PulseGroup(title: String(localized: "Speed")) {
                    SpeedLimitField(title: String(localized: "Download limit"), bytesPerSecond: $downloadLimit)
                    SpeedLimitField(title: String(localized: "Upload limit"), bytesPerSecond: $uploadLimit)
                    PulseRow(title: String(localized: "Apply speed limits"),
                             hint: String(localized: "0 means no limit of its own; the global limits still apply.")) {
                        Button(String(localized: "Apply Limits")) { app.setLimits(download: downloadLimit, upload: uploadLimit, [s.id]) }
                            .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                            .disabled(downloadLimit == app.automation.userLimits(row).down && uploadLimit == app.automation.userLimits(row).up)
                    }
                    PulseRow(title: String(localized: "Priority"),
                             hint: String(localized: "Its share when a global speed limit is in force.")) {
                        PulseSegmented(selection: Binding(get: { app.userMetadata[s.id]?.bandwidthPriority ?? .normal },
                                                          set: { app.setBandwidthPriority($0, [s.id]) }),
                                       options: BandwidthPriority.allCases.map { (value: $0, title: $0.title) })
                            .frame(width: 210)
                            .accessibilityLabel(Text("Priority"))
                    }
                    PulseRow(title: String(localized: "Ignore global speed limits"),
                             hint: String(localized: "Only this torrent’s own limits and its group apply.")) {
                        OptionSwitch(title: String(localized: "Ignore global speed limits"),
                                     isOn: Binding(get: { app.userMetadata[s.id]?.ignoresGlobalLimits ?? false },
                                                   set: { app.setIgnoresGlobalLimits($0, [s.id]) }))
                    }
                    PulseRow(title: String(localized: "Bandwidth group"),
                             hint: String(localized: "Torrents in a group share its speed limits.")) {
                        PulsePicker(title: String(localized: "Bandwidth group"),
                                    selection: Binding(get: { row.groupID }, set: { app.setGroup($0, [s.id]) }),
                                    options: [(UUID?.none, String(localized: "None"))] + app.settings.groups.map { (UUID?.some($0.id), $0.name) },
                                    width: 200)
                    }
                }

                PulseGroup(title: String(localized: "Peers")) {
                    PulseRow(title: String(localized: "Max connections"), hint: String(localized: "Default follows the global setting.")) {
                        PulseStepper(title: String(localized: "Max connections"), value: $connections, range: 0...2000, step: 10,
                                     format: { $0 == 0 ? String(localized: "Default") : "\($0)" })
                    }
                    PulseRow(title: String(localized: "Upload slots"), hint: String(localized: "Peers you send to at the same time.")) {
                        PulseStepper(title: String(localized: "Upload slots"), value: $uploads, range: 0...500,
                                     format: { $0 == 0 ? String(localized: "Default") : "\($0)" })
                    }
                    PulseRow(title: String(localized: "Apply peer limits")) {
                        Button(String(localized: "Apply")) {
                            Task { await app.engine.setPeerLimits([s.id], connections: connections, uploads: uploads) }
                        }
                        .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                        .disabled(connections == s.maxConnections && uploads == s.maxUploads)
                    }
                }

                PulseGroup(title: String(localized: "Seeding")) {
                    PulseRow(title: String(localized: "Use custom limits for this torrent"),
                             hint: overrideLimits ? nil : globalLimitsDescription) {
                        OptionSwitch(title: String(localized: "Use custom limits for this torrent"), isOn: $overrideLimits)
                    }
                    if overrideLimits {
                        SeedingLimitsEditor(limits: $limits)
                    }
                    PulseRow(title: String(localized: "Save seeding limits"), hint: String(localized: "Also lets a torrent the limits stopped run again.")) {
                        Button(String(localized: "Save")) {
                            let value: SeedingLimits? = overrideLimits ? limits : nil
                            app.updateMetadata([s.id]) { $0.seedingLimits = value }
                            app.policyOverrides.remove(s.id)
                            app.policyStopped.remove(s.id)
                        }
                        .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                    }
                }

                PulseGroup(title: String(localized: "Download")) {
                    PulseRow(title: String(localized: "Download order"),
                             hint: String(localized: "In order helps previewing media but is slightly slower for the swarm.")) {
                        PulseSegmented(selection: Binding(get: { s.isSequential }, set: { app.setSequential($0, [s.id]) }),
                                       options: [(false, String(localized: "Rarest first")), (true, String(localized: "In order"))],
                                       compact: true)
                    }
                    PulseRow(title: String(localized: "First and last pieces early"),
                             hint: String(localized: "Lets players and archive tools read the start and end of each file sooner. Lasts until Torrentia restarts.")) {
                        Button(String(localized: "Prioritize")) { app.prioritizeFirstAndLastPieces([s.id]) }
                            .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                            .accessibilityIdentifier("options.firstLastPieces")
                    }
                    PulseRow(title: String(localized: "Force start"), hint: String(localized: "Runs even when the queue is full.")) {
                        OptionSwitch(title: String(localized: "Force start"),
                                     isOn: Binding(get: { s.isForceStarted }, set: { $0 ? app.forceStart([s.id]) : app.start([s.id]) }))
                    }
                    PulseRow(title: String(localized: "Queue position"),
                             hint: s.queuePosition >= 0 ? String(localized: "Number \(s.queuePosition + 1) in the queue.") : String(localized: "Not queued.")) {
                        HStack(spacing: 4) {
                            Button(String(localized: "Top")) { app.moveInQueue(.top, [s.id]) }
                            Button(String(localized: "Up")) { app.moveInQueue(.up, [s.id]) }
                            Button(String(localized: "Down")) { app.moveInQueue(.down, [s.id]) }
                            Button(String(localized: "Bottom")) { app.moveInQueue(.bottom, [s.id]) }
                        }
                        .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                        .disabled(s.queuePosition < 0)
                    }
                }

                if !app.settings.labels.isEmpty {
                    PulseGroup(title: String(localized: "Labels")) {
                        ForEach(app.settings.labels) { label in
                            Toggle(isOn: Binding(get: { row.labelIDs.contains(label.id) }, set: { _ in app.setLabel(label.id, [s.id]) })) {
                                HStack(spacing: 7) {
                                    Image(systemName: label.symbolName).font(.system(size: 11)).foregroundStyle(label.color.color)
                                    Text(label.name).font(Pulse.body).foregroundStyle(Pulse.text)
                                }
                            }
                            .toggleStyle(.pulseCheckbox)
                        }
                    }
                }

                PulseGroup(title: String(localized: "Maintenance")) {
                    PulseRow(title: String(localized: "Check the downloaded data"),
                             hint: String(localized: "Reads every piece on disk and fetches any that don’t match.")) {
                        Button(String(localized: "Verify Local Data")) { app.verify([s.id]) }
                            .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                    }
                    PulseRow(title: String(localized: "Ask trackers for more peers"), hint: String(localized: "Announces to every tracker now.")) {
                        Button(String(localized: "Reannounce")) { app.reannounce([s.id]) }
                            .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
                    }
                }
            }
            .padding(18)
        }
        .onAppear(perform: load)
        .onChange(of: row.id) { _, _ in load() }
        .accessibilityIdentifier("inspector.options")
    }

    private func load() {
        guard loadedFor != row.id else { return }
        loadedFor = row.id
        let s = row.snapshot
        let own = app.automation.userLimits(row)
        downloadLimit = own.down
        uploadLimit = own.up
        connections = s.maxConnections
        uploads = s.maxUploads
        let custom = app.userMetadata[s.id]?.seedingLimits
        overrideLimits = custom != nil
        limits = custom ?? app.settings.seedingLimits
    }

    private var globalLimitsDescription: String {
        let g = app.settings.seedingLimits
        guard g.isEnabled else { return String(localized: "No global seeding limits are set.") }
        var parts: [String] = []
        if let r = g.ratio { parts.append(String(localized: "ratio \(TransferFormat.ratio(r))")) }
        if let m = g.seedingMinutes { parts.append(String(localized: "\(m) min seeding")) }
        if let i = g.idleMinutes { parts.append(String(localized: "\(i) min idle")) }
        return String(localized: "Global limits: \(parts.joined(separator: ", ")), then \(g.action.title.lowercased()).")
    }
}

/// Ratio / seeding-time / idle limits with an action, as Pulse rows for a `PulseGroup`.
struct SeedingLimitsEditor: View {
    @Binding var limits: SeedingLimits

    var body: some View {
        PulseRow(title: String(localized: "Stop at ratio"), hint: String(localized: "Uploaded divided by the torrent’s size.")) {
            HStack(spacing: 10) {
                if limits.ratio != nil {
                    PulseStepper(title: String(localized: "Ratio"),
                                 value: Binding(get: { Int(((limits.ratio ?? 2) * 100).rounded()) }, set: { limits.ratio = max(0, Double($0) / 100) }),
                                 range: 0...100_000, step: 25,
                                 format: { TransferFormat.ratio(Double($0) / 100) })
                }
                OptionSwitch(title: String(localized: "Stop at ratio"),
                             isOn: Binding(get: { limits.ratio != nil }, set: { limits.ratio = $0 ? (limits.ratio ?? 2) : nil }))
            }
        }
        PulseRow(title: String(localized: "Stop after seeding for"), hint: String(localized: "Counts only the time spent seeding.")) {
            HStack(spacing: 10) {
                if limits.seedingMinutes != nil {
                    PulseStepper(title: String(localized: "Seeding time"),
                                 value: Binding(get: { limits.seedingMinutes ?? 1440 }, set: { limits.seedingMinutes = max(1, $0) }),
                                 range: 1...525_600, step: 60, format: Self.minutes)
                }
                OptionSwitch(title: String(localized: "Stop after seeding for"),
                             isOn: Binding(get: { limits.seedingMinutes != nil }, set: { limits.seedingMinutes = $0 ? (limits.seedingMinutes ?? 1440) : nil }))
            }
        }
        PulseRow(title: String(localized: "Stop when idle for"), hint: String(localized: "Time without uploading to anyone.")) {
            HStack(spacing: 10) {
                if limits.idleMinutes != nil {
                    PulseStepper(title: String(localized: "Idle time"),
                                 value: Binding(get: { limits.idleMinutes ?? 60 }, set: { limits.idleMinutes = max(1, $0) }),
                                 range: 1...10_080, step: 15, format: Self.minutes)
                }
                OptionSwitch(title: String(localized: "Stop when idle for"),
                             isOn: Binding(get: { limits.idleMinutes != nil }, set: { limits.idleMinutes = $0 ? (limits.idleMinutes ?? 60) : nil }))
            }
        }
        PulseRow(title: String(localized: "Then"), hint: String(localized: "What happens when a limit is reached.")) {
            PulsePicker(title: String(localized: "Then"), selection: $limits.action,
                        options: SeedingLimits.Action.allCases.map { ($0, $0.title) }, width: 220)
        }
    }

    /// "45 min", "24 h", "1 h 30 min".
    static func minutes(_ value: Int) -> String {
        let h = value / 60, m = value % 60
        if h == 0 { return String(localized: "\(m) min") }
        return m == 0 ? String(localized: "\(h) h") : String(localized: "\(h) h \(m) min")
    }
}

/// A bare Pulse switch for a row's trailing edge (the row supplies the visible title).
struct OptionSwitch: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        Button { isOn.toggle() } label: {
            PulseSwitchTrack(isOn: isOn, hovered: hovered).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovered = $0 }
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? Text("On") : Text("Off"))
    }
}
