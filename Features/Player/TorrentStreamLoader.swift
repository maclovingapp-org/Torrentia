import AVFoundation
import Foundation
import TorrentiaDomain
import TorrentiaEngine
import UniformTypeIdentifiers

/// Serves a torrent file to AVFoundation through a custom URL scheme, returning only bytes
/// whose pieces have been downloaded *and verified*. When AVPlayer asks for data that isn't
/// there yet (start, seek, or trailing metadata), the loader gives those pieces tight
/// libtorrent deadlines and waits, so the playhead drives piece priority.
final class TorrentStreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "torrentia-stream"

    let engine: TorrentEngine
    let torrentID: TorrentID
    let fileIndex: Int
    let fileURL: URL
    let fileSize: Int64
    let contentType: String
    let queue = DispatchQueue(label: "com.macloving.torrentia.stream-loader")

    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var waitingForPieces: ClosedRange<Int>?
    private let chunkSize: Int64 = 256 * 1024

    init(engine: TorrentEngine, torrentID: TorrentID, fileIndex: Int, fileURL: URL, fileSize: Int64) {
        self.engine = engine
        self.torrentID = torrentID
        self.fileIndex = fileIndex
        self.fileURL = fileURL
        self.fileSize = fileSize
        let realName = PartSuffix.removing(from: fileURL.lastPathComponent)
        contentType = UTType(filenameExtension: (realName as NSString).pathExtension)?.identifier ?? UTType.movie.identifier
    }

    var assetURL: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "file"
        components.path = "/" + PartSuffix.removing(from: fileURL.lastPathComponent)
        return components.url!
    }

    /// Pieces the player is currently blocked on, for the buffering indicator.
    var blockedPieces: ClosedRange<Int>? { lock.withLock { waitingForPieces } }

    func cancelAll() {
        lock.withLock {
            tasks.values.forEach { $0.cancel() }
            tasks.removeAll()
        }
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = fileSize
            info.isByteRangeAccessSupported = true
        }
        guard let dataRequest = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }
        let key = ObjectIdentifier(loadingRequest)
        let request = loadingRequest
        let start = dataRequest.requestedOffset
        let length: Int64 = dataRequest.requestsAllDataToEndOfResource ? fileSize - start : Int64(dataRequest.requestedLength)
        let task = Task { [weak self] in
            guard let self else { return }
            await self.serve(request, from: start, length: length)
            _ = self.lock.withLock { self.tasks.removeValue(forKey: key) }
        }
        lock.withLock { tasks[key] = task }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        lock.withLock { tasks.removeValue(forKey: key)?.cancel() }
    }

    // MARK: Serving

    private func serve(_ request: AVAssetResourceLoadingRequest, from start: Int64, length: Int64) async {
        var offset = start
        let end = min(fileSize, start + max(0, length))
        // The ".part" suffix can come off while playing, so read whichever name exists now.
        let finished = URL(fileURLWithPath: PartSuffix.removing(from: fileURL.path))
        var handle: FileHandle?
        defer { try? handle?.close() }
        while offset < end {
            if Task.isCancelled || request.isCancelled { return }
            let chunk = min(chunkSize, end - offset)
            guard let pieces = await engine.pieceRange(torrentID, file: fileIndex, offset: offset, length: chunk) else {
                request.finishLoading(with: CocoaError(.fileReadUnknown)); return
            }
            if await engine.havePieces(torrentID, pieces) {
                lock.withLock { waitingForPieces = nil }
                // Opened only now: before the first piece is written the file may not exist yet.
                if handle == nil { handle = (try? FileHandle(forReadingFrom: fileURL)) ?? (try? FileHandle(forReadingFrom: finished)) }
                guard let handle, (try? handle.seek(toOffset: UInt64(offset))) != nil,
                      let data = try? handle.read(upToCount: Int(chunk)), !data.isEmpty else {
                    request.finishLoading(with: CocoaError(.fileReadUnknown)); return
                }
                request.dataRequest?.respond(with: data)
                offset += Int64(data.count)
            } else {
                lock.withLock { waitingForPieces = pieces }
                // Ask for the missing pieces plus a read-ahead window, in playback order.
                let ahead = await engine.pieceRange(torrentID, file: fileIndex, offset: offset, length: 8 * 1024 * 1024) ?? pieces
                await engine.prioritizeForStreaming(torrentID, pieces: Array(ahead), firstDeadlineMilliseconds: 0, stepMilliseconds: 120)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        request.finishLoading()
    }
}
