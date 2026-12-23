import AVFoundation
import Foundation
import Observation
import TorrentiaDomain
import TorrentiaEngine

/// A single preview session: one playable file from one torrent.
@MainActor @Observable
final class PlayerSession: Identifiable {
    enum State: Equatable {
        case preparing
        case buffering(String)
        case ready
        case playing
        case failed(String)
    }

    let id = UUID()
    let torrentID: TorrentID
    let fileIndex: Int
    let fileName: String
    let player: AVPlayer
    @ObservationIgnored let loader: TorrentStreamLoader
    private(set) var state: State = .preparing
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var fileProgress: Double = 0
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusTask: Task<Void, Never>?

    init(torrentID: TorrentID, fileIndex: Int, fileName: String, loader: TorrentStreamLoader) {
        self.torrentID = torrentID
        self.fileIndex = fileIndex
        self.fileName = fileName
        self.loader = loader
        let asset = AVURLAsset(url: loader.assetURL)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 10
        player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
    }

    func begin() {
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.updateState()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        player.play()
    }

    private func tick(_ time: CMTime) {
        currentTime = time.seconds.isFinite ? time.seconds : 0
        if let d = player.currentItem?.duration.seconds, d.isFinite { duration = d }
    }

    private func updateState() {
        guard let item = player.currentItem else { return }
        switch item.status {
        case .failed:
            state = .failed(String(localized: "This file’s format can’t be streamed before it finishes downloading. Open it with Quick Look or your default app once it’s complete."))
        case .readyToPlay:
            if player.timeControlStatus == .playing { state = .playing }
            else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate || loader.blockedPieces != nil {
                state = .buffering(bufferingMessage)
            } else { state = .ready }
        default:
            state = .buffering(bufferingMessage)
        }
    }

    private var bufferingMessage: String {
        if let pieces = loader.blockedPieces {
            return String(localized: "Waiting for pieces \(pieces.lowerBound)–\(pieces.upperBound) from peers…")
        }
        return String(localized: "Buffering…")
    }

    func setProgress(_ p: Double) { fileProgress = p }

    func togglePlayback() {
        if player.timeControlStatus == .playing { player.pause() } else { player.play() }
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .positiveInfinity)
    }

    func tearDown() {
        statusTask?.cancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        loader.cancelAll()
    }
}

/// Preview-while-downloading using AVFoundation. Formats AVFoundation can't stream
/// progressively are declined honestly, with Quick Look / default app as the fallback.
@MainActor @Observable
final class PlayerController {
    @ObservationIgnored unowned let app: AppModel
    private(set) var session: PlayerSession?
    var isCollapsed = false
    @ObservationIgnored private var progressTask: Task<Void, Never>?

    init(app: AppModel) { self.app = app }

    var isActive: Bool { session != nil }

    /// Containers AVFoundation can play from partial, in-order data.
    static let streamableExtensions: Set<String> = ["mp4", "m4v", "mov", "m4a", "mp3", "aac", "wav", "aif", "aiff", "caf", "flac"]
    static let otherMediaExtensions: Set<String> = ["mkv", "avi", "wmv", "webm", "flv", "ogg", "ogv", "ts", "m2ts", "vob", "rmvb"]

    enum Capability: Equatable {
        case streamable
        case needsCompletion   // media, but not progressively playable by AVFoundation
        case notMedia
    }

    static func capability(forExtension ext: String) -> Capability {
        let e = ext.lowercased()
        if streamableExtensions.contains(e) { return .streamable }
        if otherMediaExtensions.contains(e) { return .needsCompletion }
        return .notMedia
    }

    func play(torrent id: TorrentID, file: FileStatus) async {
        stop()
        guard Self.capability(forExtension: (PartSuffix.removing(from: file.path) as NSString).pathExtension) == .streamable,
              let savePath = app.store.rows[id]?.snapshot.savePath else { return }
        let url = URL(fileURLWithPath: savePath).appendingPathComponent(file.path)
        await app.bookmarks.accessCovering(path: url.path)

        // Stream-friendly priorities: this file first, in order, with its first and last
        // pieces (where MP4/MOV keep their index) fetched immediately.
        await app.engine.setSequential([id], true)
        await app.engine.setFilePriority(id, indexes: IndexSet(integer: file.index), priority: .high)
        let head = (await app.engine.pieceRange(id, file: file.index, offset: 0, length: 2 * 1024 * 1024)).map(Array.init) ?? []
        let tailOffset = max(0, file.size - 2 * 1024 * 1024)
        let tail = (await app.engine.pieceRange(id, file: file.index, offset: tailOffset, length: file.size - tailOffset)).map(Array.init) ?? []
        await app.engine.prioritizeForStreaming(id, pieces: head + tail, firstDeadlineMilliseconds: 0, stepMilliseconds: 100)
        app.start([id])

        let loader = TorrentStreamLoader(engine: app.engine, torrentID: id, fileIndex: file.index, fileURL: url, fileSize: file.size)
        let session = PlayerSession(torrentID: id, fileIndex: file.index, fileName: file.name, loader: loader)
        self.session = session
        isCollapsed = false
        session.begin()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let s = self.session else { return }
                if let files = await self.app.engine.files(s.torrentID), s.fileIndex < files.count {
                    s.setProgress(files[s.fileIndex].progress)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        progressTask?.cancel()
        progressTask = nil
        if let session {
            session.tearDown()
            let id = session.torrentID
            Task { await app.engine.clearStreamingDeadlines(id) }
        }
        session = nil
    }

    func torrentRemoved(_ id: TorrentID) {
        if session?.torrentID == id { stop() }
    }
}
