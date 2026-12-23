import SwiftUI

/// Local help content (no network access, no embedded web view).
struct HelpView: View {
    @State private var topic: HelpTopic? = .gettingStarted
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var sidebarFocused: Bool

    var body: some View {
        WindowFrame {
            sidebar
        } content: {
            VStack(spacing: 0) {
                TopBar {
                    BarTitle(title: topic?.title ?? String(localized: "Torrentia Help"))
                    Spacer(minLength: 4)
                    BarSearchField(text: $search, prompt: String(localized: "Search help"), focus: $searchFocused)
                }
                Rectangle().fill(Pulse.line).frame(height: 1)
                if let topic {
                    ScrollView {
                        article(topic)
                            .frame(maxWidth: 620, alignment: .leading)
                            .padding(.horizontal, 32)
                            .padding(.vertical, 28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.automatic)
                } else {
                    Spacer()
                }
            }
        }
        .frame(minWidth: 680, minHeight: 460)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Topics")).pulseLabelStyle().padding(.leading, 8).padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)
                ForEach(filtered) { item in
                    PulseSidebarRow(title: item.title, symbol: item.symbol, selected: item == topic) {
                        topic = item
                    }
                    .accessibilityIdentifier("help.topic.\(item.rawValue)")
                }
                if filtered.isEmpty {
                    Text(String(localized: "No topics match “\(search)”."))
                        .font(Pulse.small)
                        .foregroundStyle(Pulse.text3)
                        .padding(.horizontal, 8)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, WindowMetrics.trafficLightsInset)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.never)
        .focusable()
        .focused($sidebarFocused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Help topics"))
    }

    private func move(_ delta: Int) {
        let list = filtered
        guard !list.isEmpty else { return }
        let index = topic.flatMap { list.firstIndex(of: $0) } ?? (delta > 0 ? -1 : list.count)
        topic = list[min(max(index + delta, 0), list.count - 1)]
    }

    // MARK: Article

    private func article(_ topic: HelpTopic) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: topic.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Pulse.green)
                    .frame(width: 36, height: 36)
                    .background(Pulse.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Pulse.line, lineWidth: 1))
                    .accessibilityHidden(true)
                Text(topic.title)
                    .font(Pulse.font(24, .regular, relativeTo: .title))
                    .foregroundStyle(Pulse.text)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(String(localized: "Torrentia Help")).pulseLabelStyle().padding(.top, 14)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(topic.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(Pulse.font(13.5, relativeTo: .body))
                        .foregroundStyle(Pulse.text2)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 12)
        }
    }

    private var filtered: [HelpTopic] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return HelpTopic.allCases }
        return HelpTopic.allCases.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.paragraphs.contains { $0.localizedCaseInsensitiveContains(q) } }
    }
}

enum HelpTopic: String, CaseIterable, Identifiable {
    case gettingStarted, adding, organizing, speeds, network, security, remote, rss, creating, troubleshooting
    var id: String { rawValue }

    var title: String {
        switch self {
        case .gettingStarted: String(localized: "Getting Started")
        case .adding: String(localized: "Adding Torrents")
        case .organizing: String(localized: "Filters, Labels and Search")
        case .speeds: String(localized: "Speed and Queue")
        case .network: String(localized: "Network and Firewall")
        case .security: String(localized: "Security Center")
        case .remote: String(localized: "Remote Access")
        case .rss: String(localized: "RSS and Automation")
        case .creating: String(localized: "Creating Torrents")
        case .troubleshooting: String(localized: "Troubleshooting")
        }
    }

    var symbol: String {
        switch self {
        case .gettingStarted: "sparkles"
        case .adding: "plus.circle"
        case .organizing: "line.3.horizontal.decrease.circle"
        case .speeds: "speedometer"
        case .network: "network"
        case .security: "lock.shield"
        case .remote: "iphone.and.arrow.forward"
        case .rss: "dot.radiowaves.up.forward"
        case .creating: "hammer"
        case .troubleshooting: "wrench.and.screwdriver"
        }
    }

    var paragraphs: [String] {
        switch self {
        case .gettingStarted: [
            String(localized: "Torrentia downloads and shares files with BitTorrent. Open a .torrent file (⌘O), paste a magnet link (⌘L), or drag either onto the window or the Dock icon."),
            String(localized: "Select a torrent to see details in the inspector (⌥⌘I): overview, activity, files, peers, trackers, pieces and per-torrent options."),
            String(localized: "Closing the window keeps transfers running. Quit Torrentia (⌘Q) to stop them; progress is saved and resumes next time."),
        ]
        case .adding: [
            String(localized: "Before adding, Torrentia shows the files, their sizes and free space at the destination. Uncheck files you don’t want, or set priorities."),
            String(localized: "Choose “Download in order” to download pieces in sequence. It helps when previewing media while it downloads."),
            String(localized: "Torrent links must use HTTPS. Duplicates are detected before adding, even across v1 and v2 hashes."),
        ]
        case .organizing: [
            String(localized: "The sidebar filters by state. Labels, bandwidth groups, trackers and smart filters appear below. Drag torrents onto a label to apply it."),
            String(localized: "Search matches names, file names, tracker hosts, labels, hashes and locations. Narrow a term with label:, tracker:, hash:, file: or path:."),
            String(localized: "Choose compact or comfortable rows in Settings › General or the View menu. Right-click the column headers to show or hide columns."),
        ]
        case .speeds: [
            String(localized: "Set normal and alternative limits in Settings › Bandwidth. Switch to alternative speeds from the toolbar, the status bar or ⇧⌘T."),
            String(localized: "The bandwidth schedule can switch to alternative speeds or pause transfers on chosen days and times."),
            String(localized: "The queue limits how many torrents download or seed at once. Force Start (⌥⌘R) bypasses it for one torrent."),
            String(localized: "Seeding limits stop a torrent after a ratio, a seeding time or a period without uploads."),
        ]
        case .network: [
            String(localized: "Torrentia works with outgoing connections alone. Accepting incoming connections lets more peers reach you."),
            String(localized: "If the macOS firewall is on: System Settings → Network → Firewall → Options…, then allow incoming connections for Torrentia."),
            String(localized: "UPnP and NAT-PMP ask your router to forward the port. Behind carrier-grade NAT no Mac setting can open it."),
            String(localized: "Encryption, proxies and VPN binding change how traffic travels. None of them makes you anonymous."),
        ]
        case .security: [
            String(localized: "Torrentia inspects torrents before adding them and flags executables, scripts, installers, double extensions, look-alike characters, hidden files and unsafe paths."),
            String(localized: "Findings are advice. Torrentia verifies that downloaded pieces match the torrent, but can’t tell whether content is benign. Files keep macOS quarantine so Gatekeeper checks apps before they open."),
            String(localized: "Torrentia never runs downloaded files."),
        ]
        case .remote: [
            String(localized: "Remote Access is off by default. When enabled it listens only on this Mac unless you separately allow the local network, which requires HTTPS."),
            String(localized: "Sign in with the password shown once in Settings, or a single-use pairing code. Credentials never appear in URLs. Every sign-in and command is logged."),
            String(localized: "Torrentia never opens the Remote Access port on your router."),
        ]
        case .rss: [
            String(localized: "Add HTTPS feeds in the RSS window. Rules match titles by text, wildcard or regular expression, with include/exclude words, episode ranges, quality and size."),
            String(localized: "Preview a rule before enabling it, and use Dry Run to see what all rules would add. Already-downloaded episodes are skipped."),
            String(localized: "Completion actions can notify, reveal, move, label, stop seeding or open an app you choose. Scripts are an advanced opt-in and must live in Torrentia’s Application Scripts folder."),
        ]
        case .creating: [
            String(localized: "Create v1, v2 or hybrid torrents from a file or folder. Hybrid is the most compatible."),
            String(localized: "Hashing runs in the background and can be cancelled. The result is validated before you save it, and Torrentia can start seeding it right away."),
        ]
        case .troubleshooting: [
            String(localized: "Closed port: use Network Health to test. Check the firewall steps and your router; many networks can’t accept incoming connections, which is fine."),
            String(localized: "Denied folder access: choose the folder again in Settings › Downloads. Torrentia only accesses folders you pick."),
            String(localized: "Drive disconnected: affected torrents pause and resume automatically when the drive is back. Nothing is deleted."),
            String(localized: "Damaged saved data: Torrentia restores the last good copy and keeps the damaged file for diagnosis. Export diagnostics from the File menu if problems continue."),
            String(localized: "Updates: this build has no update feed configured, so update checks are unavailable until Torrentia is distributed with one."),
        ]
        }
    }
}
