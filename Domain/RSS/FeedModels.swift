import Foundation

public struct RSSFeed: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var url: URL
    public var isEnabled: Bool
    public var refreshIntervalMinutes: Int
    public var lastRefreshed: Date?
    public var lastError: String?
    public var etag: String?
    public var lastModified: String?

    public init(id: UUID = UUID(), name: String, url: URL, isEnabled: Bool = true, refreshIntervalMinutes: Int = 30,
                lastRefreshed: Date? = nil, lastError: String? = nil, etag: String? = nil, lastModified: String? = nil) {
        self.id = id; self.name = name; self.url = url; self.isEnabled = isEnabled
        self.refreshIntervalMinutes = max(5, refreshIntervalMinutes)
        self.lastRefreshed = lastRefreshed; self.lastError = lastError; self.etag = etag; self.lastModified = lastModified
    }

    /// Feeds are fetched over HTTPS only. Loopback HTTP is permitted for local test fixtures.
    public static func isAllowedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased() else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && (host == "localhost" || host == "127.0.0.1" || host == "::1")
    }

    public func isDue(now: Date) -> Bool {
        guard isEnabled else { return false }
        guard let lastRefreshed else { return true }
        return now.timeIntervalSince(lastRefreshed) >= Double(refreshIntervalMinutes) * 60
    }
}

public struct FeedItem: Sendable, Codable, Hashable, Identifiable {
    public var id: String
    public var feedID: UUID
    public var title: String
    public var link: URL?
    public var torrentURL: URL?
    public var magnetURI: String?
    public var infoHash: String?
    public var size: Int64?
    public var publishedDate: Date?
    public var summary: String?

    public init(id: String, feedID: UUID, title: String, link: URL? = nil, torrentURL: URL? = nil, magnetURI: String? = nil,
                infoHash: String? = nil, size: Int64? = nil, publishedDate: Date? = nil, summary: String? = nil) {
        self.id = id; self.feedID = feedID; self.title = title; self.link = link; self.torrentURL = torrentURL
        self.magnetURI = magnetURI; self.infoHash = infoHash; self.size = size; self.publishedDate = publishedDate
        self.summary = summary
    }

    /// What Torrentia would add for this item: a magnet link wins over a torrent URL because
    /// it needs no extra fetch.
    public var downloadTarget: TorrentInput? {
        if let magnetURI, let magnet = try? MagnetLink(parsing: magnetURI) { return .magnet(magnet) }
        if let torrentURL, let scheme = torrentURL.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            return .remoteTorrent(torrentURL)
        }
        if let link, link.pathExtension.lowercased() == "torrent" { return .remoteTorrent(link) }
        return nil
    }
}

public struct ParsedFeed: Sendable, Equatable {
    public enum Format: String, Sendable { case rss, atom }
    public var title: String?
    public var format: Format
    public var items: [FeedItem]
}

/// A failed refresh, kept so the user can see what went wrong and when.
public struct FeedFailure: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var feedID: UUID
    public var date: Date
    public var message: String
    public init(id: UUID = UUID(), feedID: UUID, date: Date, message: String) {
        self.id = id; self.feedID = feedID; self.date = date; self.message = message
    }
}
