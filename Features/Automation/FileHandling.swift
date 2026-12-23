import AppKit
import Foundation
import TorrentiaDomain
import TorrentiaEngine
import TorrentiaPersistence
import UniformTypeIdentifiers

// MARK: - Unfinished folder and ".part" files

extension AutomationController {
    /// Gives a torrent's unfinished files the ".part" suffix when that setting is on.
    func markPartFiles(_ id: TorrentID) {
        guard app.settings.partSuffixEnabled, app.userMetadata[id]?.usesPartSuffix != true else { return }
        Task {
            guard let files = await app.engine.files(id), !files.isEmpty else { return }
            let renames = PartSuffix.renamesToMark(files)
            for r in renames { await app.engine.renameFile(id, index: r.index, to: r.path) }
            app.updateMetadata([id]) { $0.usesPartSuffix = true }
        }
    }

    /// Takes the suffix off finished files, or off every file when `all` is set.
    func unmarkPartFiles(_ id: TorrentID, all: Bool = false) {
        guard app.userMetadata[id]?.usesPartSuffix == true else { return }
        Task {
            guard let files = await app.engine.files(id) else { return }
            for r in PartSuffix.renamesToUnmark(files, includingUnfinished: all) {
                await app.engine.renameFile(id, index: r.index, to: r.path)
            }
            if all { app.updateMetadata([id]) { $0.usesPartSuffix = false } }
        }
    }

    /// One file finished: drop its suffix.
    func partFileCompleted(_ id: TorrentID, index: Int) {
        guard app.userMetadata[id]?.usesPartSuffix == true else { return }
        Task {
            guard let files = await app.engine.files(id), index < files.count, PartSuffix.has(files[index].path) else { return }
            await app.engine.renameFile(id, index: index, to: PartSuffix.removing(from: files[index].path))
        }
    }

    /// The setting changed: apply it to every torrent in the library.
    func partSuffixSettingChanged(enabled: Bool) {
        for id in app.store.rows.keys {
            if enabled {
                if let s = app.store.rows[id]?.snapshot, s.hasMetadata, s.progress < 1 { markPartFiles(id) }
            } else {
                unmarkPartFiles(id, all: true)
            }
        }
    }

    /// A finished torrent that downloaded into the unfinished folder moves to its destination.
    /// Returns whether a move was started.
    @discardableResult
    func moveOutOfIncompleteFolder(_ id: TorrentID) -> Bool {
        guard let target = app.userMetadata[id]?.finalSavePath else { return false }
        app.updateMetadata([id]) { $0.finalSavePath = nil }
        guard app.store.rows[id]?.snapshot.savePath != target else { return false }
        Task {
            await app.bookmarks.accessCovering(path: target)
            await app.engine.moveStorage([id], to: target)
        }
        return true
    }
}

// MARK: - Renaming, exporting and locating data

extension AppModel {
    /// Renames a torrent's top-level folder (or its single file) on disk and shows the new
    /// name everywhere. Needs the torrent's metadata.
    func renameTorrent(_ id: TorrentID, to newName: String) {
        Task {
            guard let files = await engine.files(id), let plan = TorrentRenamer.plan(files: files, newName: newName) else { return }
            if let path = store.rows[id]?.snapshot.savePath { await bookmarks.accessCovering(path: path) }
            for (index, path) in plan.renames.sorted(by: { $0.key < $1.key }) {
                await engine.renameFile(id, index: index, to: path)
            }
            updateMetadata([id]) { $0.displayName = plan.topName }
            await library.audit(AuditEntry(category: .importing, event: "renamed", detail: plan.topName, succeeded: true))
        }
    }

    /// Saves torrents as .torrent files: a save panel for one, a folder for several.
    func exportTorrentFiles(_ ids: [TorrentID]? = nil) {
        let ids = (ids ?? targetIDs).filter { store.rows[$0]?.snapshot.hasMetadata == true }
        guard !ids.isEmpty else { return }
        Task {
            var files: [(name: String, data: Data)] = []
            for id in ids {
                guard let data = await engine.torrentFile(id) else { continue }
                files.append((TorrentFileExport.fileName(for: store.rows[id]?.name ?? id.short), data))
            }
            guard !files.isEmpty else {
                showBanner(Banner(id: "export-torrent", kind: .error, title: String(localized: "Couldn’t save the torrent file"),
                                  message: String(localized: "Torrentia doesn’t have this torrent’s full metadata yet.")))
                return
            }
            if files.count == 1 {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = files[0].name
                panel.allowedContentTypes = [DefaultApp.torrentType]
                panel.canCreateDirectories = true
                guard panel.runModal() == .OK, let url = panel.url else { return }
                write([(url, files[0].data)])
            } else {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.prompt = String(localized: "Save Here")
                panel.message = String(localized: "Choose a folder for \(files.count) torrent files")
                guard panel.runModal() == .OK, let folder = panel.url else { return }
                write(files.map { (TorrentFileExport.uniqueURL(in: folder, name: $0.name), $0.data) })
            }
        }
    }

    private func write(_ items: [(URL, Data)]) {
        var failed: [String] = []
        for (url, data) in items {
            do { try data.write(to: url, options: .atomic) } catch { failed.append(url.lastPathComponent) }
        }
        if !failed.isEmpty {
            showBanner(Banner(id: "export-torrent", kind: .error, title: String(localized: "Couldn’t save some torrent files"),
                              message: ListFormatter.localizedString(byJoining: failed)))
        }
    }

    /// Points torrents at a folder that already holds their data; nothing is moved.
    func locateData(_ ids: [TorrentID], in folder: URL) {
        Task {
            _ = try? await bookmarks.remember(folder, role: .movedData)
            await engine.locateStorage(ids, at: folder.path)
            await engine.refresh()
        }
    }
}

enum TorrentFileExport {
    /// A safe file name: the torrent's name with ".torrent", without path separators.
    static func fileName(for name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty || cleaned.hasPrefix(".") ? "torrent" + cleaned : cleaned
        return String(base.prefix(200)) + ".torrent"
    }

    static func uniqueURL(in folder: URL, name: String) -> URL {
        var url = folder.appendingPathComponent(name)
        var n = 2
        let stem = (name as NSString).deletingPathExtension
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(stem) \(n).torrent")
            n += 1
        }
        return url
    }
}
