import AppKit
import Foundation
import TorrentiaDomain
import TorrentiaPersistence
import UniformTypeIdentifiers

/// Standard open/save panels. The sandbox grants access to whatever the user picks, and
/// Torrentia keeps it with security-scoped bookmarks where it needs to persist.
@MainActor
enum OpenPanels {
    static var torrentType: UTType { UTType(importedAs: "org.bittorrent.torrent", conformingTo: .data) }

    static func chooseTorrents(_ app: AppModel) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [torrentType]
        panel.message = String(localized: "Choose one or more .torrent files")
        panel.prompt = String(localized: "Open")
        guard panel.runModal() == .OK else { return }
        app.add.open(fileURLs: panel.urls, origin: .user)
    }

    static func chooseFolder(message: String, prompt: String = String(localized: "Choose"), startingAt: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = prompt
        panel.directoryURL = startingAt ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseFileOrFolder(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseApplication() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = String(localized: "Choose an app to open completed downloads with")
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func save(data: Data, suggestedName: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            // A Pulse banner in the main window instead of a stock alert.
            AppDelegate.model.showBanner(Banner(id: "save-failed-\(url.lastPathComponent)", kind: .error,
                                                title: String(localized: "Couldn’t save “\(url.lastPathComponent)”"),
                                                message: error.localizedDescription))
            return nil
        }
    }
}

/// Exports a redacted diagnostics report chosen by the user with a save panel.
@MainActor
enum Diagnostics {
    static func report(_ app: AppModel) async -> String {
        let r = Redactor()
        let s = app.settings
        var lines: [String] = []
        lines.append("Torrentia diagnostics — \(Date().formatted(.iso8601))")
        lines.append("Version: \(app.version) · Engine: \(TorrentiaEngineInfo.version) (\(AppVersion.engineCommit.prefix(12)))")
        lines.append("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString) · Memory: \(ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory))")
        lines.append("Sandboxed: \(app.environment.isSandboxed) · Engine phase: \(String(describing: app.phase))")
        lines.append("")
        lines.append("== Network ==")
        lines.append("Listen port: \(app.listenStatus.listenPort) endpoints: \(app.listenStatus.listeningEndpoints.joined(separator: ", "))")
        lines.append("Listen errors: \(app.listenStatus.listenErrors.joined(separator: "; "))")
        lines.append("UPnP: \(app.listenStatus.upnp) NAT-PMP: \(app.listenStatus.natpmp)")
        lines.append("TCP \(s.engine.enableTCP) uTP \(s.engine.enableUTP) IPv6 \(s.engine.enableIPv6) DHT \(s.engine.enableDHT) (\(app.session.dhtNodes) nodes) PEX \(s.engine.enablePEX) LSD \(s.engine.enableLSD)")
        lines.append("Encryption: \(s.engine.encryption.rawValue) Proxy: \(s.engine.proxy.kind.rawValue) Bind: \(s.engine.bindInterface ?? "any") VPN-only: \(s.engine.vpnOnlyMode)")
        lines.append("Incoming connections observed: \(app.session.hasIncomingConnections)")
        lines.append("")
        lines.append("== Library ==")
        let counts = app.store.statusCounts.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\($0.value)" }
        lines.append(counts.joined(separator: " "))
        for row in app.store.rows.values.sorted(by: { $0.name < $1.name }).prefix(200) {
            let snap = row.snapshot
            lines.append("- \(snap.id.short) \(snap.activity.rawValue) \(TransferFormat.percent(snap.progress)) peers \(snap.connectedPeers) tracker \(snap.trackerHost ?? "-") \(snap.errorMessage ?? "")")
        }
        lines.append("")
        lines.append("== Recent log (redacted) ==")
        lines.append(await app.log.contents().suffix(200_000).description)
        return r.redact(lines.joined(separator: "\n"))
    }

    static func export(_ app: AppModel) {
        Task {
            let text = await report(app)
            let name = "Torrentia Diagnostics \(Date().formatted(.iso8601.year().month().day())).txt"
            _ = OpenPanels.save(data: Data(text.utf8), suggestedName: name, type: .plainText)
        }
    }
}

enum TorrentiaEngineInfo {
    static var version: String { "libtorrent-rasterbar 2.1.3" }
}
