import Foundation
import TorrentiaDomain

/// A size-bounded, redacted text log for diagnostics export. Two files rotate
/// (`torrentia.log`, `torrentia.1.log`), so disk usage never exceeds `2 × maxBytes`.
public actor BoundedLog {
    public let directory: URL
    public let maxBytes: Int
    private let redactor: Redactor
    private var handle: FileHandle?
    private var currentSize = 0
    private var buffer: [String] = []

    public init(directory: URL, maxBytes: Int = 1_048_576, redactor: Redactor = Redactor()) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.redactor = redactor
    }

    var currentURL: URL { directory.appendingPathComponent("torrentia.log") }
    var previousURL: URL { directory.appendingPathComponent("torrentia.1.log") }

    public func append(_ category: String, _ message: String, date: Date = Date()) {
        let line = "\(date.formatted(.iso8601)) [\(category)] \(redactor.redact(message))\n"
        buffer.append(line)
        if buffer.count >= 16 { flush() }
    }

    public func flush() {
        guard !buffer.isEmpty else { return }
        let data = Data(buffer.joined().utf8)
        buffer.removeAll()
        do {
            if handle == nil { try openHandle() }
            if currentSize + data.count > maxBytes { try rotate() }
            try handle?.write(contentsOf: data)
            currentSize += data.count
        } catch {
            handle = nil
        }
    }

    private func openHandle() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: currentURL.path) {
            FileManager.default.createFile(atPath: currentURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try FileHandle(forWritingTo: currentURL)
        currentSize = Int(try handle?.seekToEnd() ?? 0)
    }

    private func rotate() throws {
        try handle?.close()
        handle = nil
        let fm = FileManager.default
        try? fm.removeItem(at: previousURL)
        try? fm.moveItem(at: currentURL, to: previousURL)
        try openHandle()
    }

    /// Returns the redacted log contents (older file first) for diagnostics export.
    /// Empties the log (both the current and the rotated file).
    public func clear() {
        buffer.removeAll()
        try? handle?.close()
        handle = nil
        currentSize = 0
        try? FileManager.default.removeItem(at: currentURL)
        try? FileManager.default.removeItem(at: previousURL)
    }

    public func contents() -> String {
        flush()
        let older = (try? String(contentsOf: previousURL, encoding: .utf8)) ?? ""
        let newer = (try? String(contentsOf: currentURL, encoding: .utf8)) ?? ""
        return older + newer
    }

    public func close() {
        flush()
        try? handle?.close()
        handle = nil
    }
}
