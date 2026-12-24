import Compression
import Foundation
import TorrentiaDomain

/// Loads IP blocklists (plain text or gzip) with streaming parsing, so a multi-megabyte list
/// never has to be held in memory as one string.
public enum BlocklistLoader {
    public struct Result: Sendable, Equatable {
        public var v4: Data
        public var v6: Data
        public var ruleCount: Int
        public var malformedLines: Int
        public var loadedAt: Date
    }

    public enum LoadError: Error, Sendable, LocalizedError {
        case insecureURL, httpStatus(Int), tooLarge, empty, decompression
        public var errorDescription: String? {
            switch self {
            case .insecureURL: String(localized: "Blocklists must be downloaded over HTTPS.")
            case .httpStatus(let code): String(localized: "The server responded with HTTP \(code).")
            case .tooLarge: String(localized: "The blocklist is larger than 200 MB.")
            case .empty: String(localized: "The blocklist didn’t contain any usable rules.")
            case .decompression: String(localized: "The compressed blocklist couldn’t be read.")
            }
        }
    }

    public static let maximumBytes: Int64 = 200 * 1024 * 1024
    static let maximumExpandedBytes: Int64 = 2 * 1024 * 1024 * 1024
    static let maximumLineBytes = 64 * 1024

    /// Downloads a list over HTTPS into a temporary file, then parses it.
    public static func download(from url: URL, session: URLSession = .shared) async throws -> Result {
        guard url.scheme?.lowercased() == "https" || url.host() == "127.0.0.1" || url.host() == "localhost" else {
            throw LoadError.insecureURL
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 60
        let (tempURL, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LoadError.httpStatus(http.statusCode)
        }
        return try parse(fileAt: tempURL)
    }

    /// Parses a local file (plain or gzip). Runs synchronously; call off the main actor.
    public static func parse(fileAt url: URL) throws -> Result {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard size <= maximumBytes else { throw LoadError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var parser = BlocklistParser()
        var lineBuffer = Data()
        var isSkippingLine = false
        var total: Int64 = 0
        func consume(_ chunk: Data) throws {
            // A small compressed file can expand to almost anything.
            total += Int64(chunk.count)
            guard total <= maximumExpandedBytes else { throw LoadError.tooLarge }
            var chunk = chunk
            if isSkippingLine {
                guard let newline = chunk.firstIndex(of: 0x0A) else { return }
                chunk = chunk[(newline + 1)...]
                isSkippingLine = false
            }
            lineBuffer.append(chunk)
            var start = lineBuffer.startIndex
            while let newline = lineBuffer[start...].firstIndex(of: 0x0A) {
                let lineData = lineBuffer[start..<newline]
                if let line = String(data: lineData, encoding: .utf8) ?? String(data: lineData, encoding: .isoLatin1) {
                    parser.consume(line: Substring(line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))))
                }
                start = lineBuffer.index(after: newline)
            }
            lineBuffer.removeSubrange(lineBuffer.startIndex..<start)
            if lineBuffer.count > maximumLineBytes {
                lineBuffer.removeAll()
                isSkippingLine = true
            }
        }

        let head = try handle.read(upToCount: 10) ?? Data()
        let isGzip = head.count >= 2 && head[head.startIndex] == 0x1F && head[head.startIndex + 1] == 0x8B
        if isGzip {
            try handle.seek(toOffset: 0)
            let all = try handle.readToEnd() ?? Data()
            guard let payload = gzipPayload(all) else { throw LoadError.decompression }
            do {
                let filter = try InputFilter(.decompress, using: .zlib) { (length: Int) -> Data? in
                    payload.read(length)
                }
                while let chunk = try filter.readData(ofLength: 256 * 1024), !chunk.isEmpty {
                    try autoreleasepool { try consume(chunk) }
                }
            } catch let error as LoadError {
                throw error
            } catch {
                throw LoadError.decompression
            }
        } else {
            try consume(head)
            while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
                try autoreleasepool { try consume(chunk) }
            }
        }
        if !lineBuffer.isEmpty, let last = String(data: lineBuffer, encoding: .utf8) {
            parser.consume(line: Substring(last))
        }
        guard !parser.ranges.isEmpty else { throw LoadError.empty }
        let packed = BlocklistParser.pack(parser.ranges)
        return Result(v4: packed.v4, v6: packed.v6, ruleCount: parser.ranges.count,
                      malformedLines: parser.malformedLines, loadedAt: Date())
    }

    /// Strips the gzip header/trailer (RFC 1952), returning a reader over the raw deflate stream.
    static func gzipPayload(_ data: Data) -> ChunkReader? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var index = 10
        if flags & 0x04 != 0 {   // FEXTRA
            guard index + 2 <= bytes.count else { return nil }
            index += 2 + Int(bytes[index]) + Int(bytes[index + 1]) << 8
        }
        if flags & 0x08 != 0 { while index < bytes.count && bytes[index] != 0 { index += 1 }; index += 1 }  // FNAME
        if flags & 0x10 != 0 { while index < bytes.count && bytes[index] != 0 { index += 1 }; index += 1 }  // FCOMMENT
        if flags & 0x02 != 0 { index += 2 }   // FHCRC
        guard index < bytes.count - 8 else { return nil }
        return ChunkReader(Data(bytes[index..<(bytes.count - 8)]))
    }

    final class ChunkReader {
        private let data: Data
        private var offset = 0
        init(_ data: Data) { self.data = data }
        func read(_ length: Int) -> Data? {
            guard offset < data.count else { return nil }
            let end = min(data.count, offset + length)
            defer { offset = end }
            return data.subdata(in: offset..<end)
        }
    }
}
