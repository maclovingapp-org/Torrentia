import Foundation
import Security
import TorrentEngineBridge
import TorrentiaDomain

/// Stateless metadata helpers backed by libtorrent's parsers.
public enum TorrentInspection {
    public static var engineVersion: String { TEBTorrentFactory.libtorrentVersion() }

    /// Parses `.torrent` bytes. Throws `EngineError.invalidTorrent` for malformed input.
    public static func parse(torrentData data: Data) throws -> TorrentMetadata {
        do {
            return BridgeMapping.metadata(try TEBTorrentFactory.parseTorrentData(data))
        } catch {
            throw EngineError(error)
        }
    }

    /// Validates a resume file and returns the torrent it belongs to.
    public static func torrentID(forResumeData data: Data) -> TorrentID? {
        (try? TEBTorrentFactory.torrentID(forResumeData: data)).flatMap(TorrentID.init)
    }
}

/// Options for creating a new torrent.
public struct TorrentCreationRequest: Sendable, Hashable {
    public enum Version: String, Sendable, CaseIterable, Identifiable {
        case hybrid, v1, v2
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .hybrid: String(localized: "Hybrid (v1 + v2), most compatible")
            case .v1: String(localized: "v1 only")
            case .v2: String(localized: "v2 only")
            }
        }
    }

    public var sourcePath: String
    public var version: Version = .hybrid
    public var pieceSize: Int = 0                // 0 = automatic
    public var isPrivate: Bool = false
    public var trackers: [TrackerEntry] = []
    public var webSeeds: [String] = []
    public var comment: String = ""
    public var source: String = ""
    public var includeCreationDate: Bool = true
    public var includeHiddenFiles: Bool = false
    public var excludePatterns: [String] = [".DS_Store", "Thumbs.db", "*.part", "*.!qB", "desktop.ini"]

    public init(sourcePath: String) { self.sourcePath = sourcePath }

    public static let pieceSizeChoices: [Int] = (14...25).map { 1 << $0 }   // 16 KiB … 32 MiB

    /// Parses a tracker list where blank lines separate tiers.
    public static func parseTrackerTiers(_ text: String) -> [TrackerEntry] {
        var result: [TrackerEntry] = []
        var tier = 0
        var tierHasEntries = false
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if tierHasEntries { tier += 1; tierHasEntries = false }
                continue
            }
            result.append(TrackerEntry(url: trimmed, tier: tier))
            tierHasEntries = true
        }
        return result
    }
}

public struct TorrentCreationResult: Sendable {
    public var torrentData: Data
    public var metadata: TorrentMetadata
}

/// Creates torrents off the main actor with progress and cancellation.
public enum TorrentCreator {
    public struct Progress: Sendable, Equatable {
        public var piecesHashed: Int
        public var totalPieces: Int
        public var fraction: Double { totalPieces > 0 ? Double(piecesHashed) / Double(totalPieces) : 0 }
        public init(piecesHashed: Int, totalPieces: Int) { self.piecesHashed = piecesHashed; self.totalPieces = totalPieces }
    }

    /// Hashes on a background thread. Cancel the calling task to abort hashing.
    public static func create(_ request: TorrentCreationRequest,
                              progress: @escaping @Sendable (Progress) -> Void) async throws -> TorrentCreationResult {
        let cancelFlag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let thread = Thread {
                    let options = TEBCreateTorrentOptions()
                    options.sourcePath = request.sourcePath
                    options.version = switch request.version { case .hybrid: .hybrid; case .v1: .V1; case .v2: .V2 }
                    options.pieceSize = Int32(request.pieceSize)
                    options.isPrivate = request.isPrivate
                    options.trackers = request.trackers.map { TEBTrackerEntry(url: $0.url, tier: Int32($0.tier)) }
                    options.webSeeds = request.webSeeds
                    options.comment = request.comment.isEmpty ? nil : request.comment
                    options.source = request.source.isEmpty ? nil : request.source
                    options.creator = "Torrentia"
                    options.includeCreationDate = request.includeCreationDate
                    options.includeHiddenFiles = request.includeHiddenFiles
                    options.excludePatterns = request.excludePatterns
                    let throttle = ProgressThrottle(interval: 0.1)
                    let result = Result<TorrentCreationResult, Error> {
                        let r = try TEBTorrentFactory.createTorrent(options, progress: { done, total in
                            // Throttle progress callbacks to ~10 per second.
                            if throttle.shouldReport(final: done == total) {
                                progress(Progress(piecesHashed: Int(done), totalPieces: Int(total)))
                            }
                        }, isCancelled: { cancelFlag.isSet })
                        return TorrentCreationResult(torrentData: r.torrentData, metadata: BridgeMapping.metadata(r.metadata))
                    }
                    continuation.resume(with: result.mapError { EngineError($0) })
                }
                thread.name = "com.macloving.torrentia.torrent-creator"
                thread.qualityOfService = .utility
                thread.start()
            }
        } onCancel: {
            cancelFlag.set()
        }
    }
}

/// Rate-limits progress reporting across threads.
final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    private let interval: TimeInterval
    init(interval: TimeInterval) { self.interval = interval }
    func shouldReport(final: Bool) -> Bool {
        lock.withLock {
            let now = Date()
            guard final || now.timeIntervalSince(last) >= interval else { return false }
            last = now
            return true
        }
    }
}

/// A thread-safe one-way flag.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Creates the self-signed identity Remote Access uses for TLS on the local network.
public enum RemoteAccessCertificate {
    public struct Generated: Sendable {
        public var pkcs12: Data
        public var password: String
        public var fingerprint: String
    }

    public static func generate(hostNames: [String], ipAddresses: [String]) throws -> Generated {
        var bytes = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw EngineError.failed("Couldn’t generate randomness for the certificate password.")
        }
        let password = Data(bytes).base64EncodedString()
        var fingerprint: NSString?
        do {
            let data = try TEBCertificateFactory.selfSignedPKCS12(
                withCommonName: hostNames.first ?? "Torrentia Remote Access", dnsNames: hostNames,
                ipAddresses: ipAddresses, validDays: 397, password: password, sha256Fingerprint: &fingerprint)
            return Generated(pkcs12: data, password: password, fingerprint: (fingerprint as String?) ?? "")
        } catch {
            throw EngineError(error)
        }
    }

    /// Imports PKCS#12 data into memory (never the login keychain) and returns the identity.
    public static func identity(pkcs12: Data, password: String) throws -> SecIdentity {
        let options: [String: Any] = [kSecImportExportPassphrase as String: password,
                                      kSecImportToMemoryOnly as String: true]
        var items: CFArray?
        let status = SecPKCS12Import(pkcs12 as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let array = items as? [[String: Any]], let first = array.first,
              let identityRef = first[kSecImportItemIdentity as String] else {
            throw EngineError.failed((SecCopyErrorMessageString(status, nil) as String?) ?? "PKCS#12 import failed (\(status))")
        }
        // swiftlint:disable:next force_cast
        return identityRef as! SecIdentity
    }
}
