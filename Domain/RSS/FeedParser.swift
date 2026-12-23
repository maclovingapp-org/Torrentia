import Foundation

/// Streaming RSS 2.0 / Atom 1.0 parser built on `XMLParser` (SAX-style, constant memory per
/// element). External entities are never resolved.
public enum FeedParser {
    public static let maximumFeedBytes = 16 * 1024 * 1024
    public static let maximumItems = 2_000

    public enum ParseError: Error, Sendable, Equatable, LocalizedError {
        case tooLarge
        case notAFeed
        case malformed(String)

        public var errorDescription: String? {
            switch self {
            case .tooLarge: String(localized: "The feed is larger than 16 MB.")
            case .notAFeed: String(localized: "The response isn’t an RSS or Atom feed.")
            case .malformed(let detail): String(localized: "The feed couldn’t be read: \(detail)")
            }
        }
    }

    public static func parse(data: Data, feedID: UUID) throws(ParseError) -> ParsedFeed {
        guard data.count <= maximumFeedBytes else { throw .tooLarge }
        let delegate = FeedParserDelegate(feedID: feedID)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = delegate
        let ok = parser.parse()
        guard let format = delegate.format else {
            // The delegate aborts on a non-feed root element, which XMLParser reports as an error.
            if delegate.rejectedRoot { throw .notAFeed }
            if !ok, let error = parser.parserError { throw .malformed(error.localizedDescription) }
            throw .notAFeed
        }
        // A truncated feed still yields the items parsed before the error.
        if !ok && delegate.items.isEmpty, let error = parser.parserError {
            throw .malformed(error.localizedDescription)
        }
        return ParsedFeed(title: delegate.channelTitle, format: format, items: delegate.items)
    }

    // MARK: Helpers shared with tests

    static let magnetPattern = try! NSRegularExpression(pattern: #"magnet:\?[^\s"'<>]+"#, options: [.caseInsensitive])

    static func firstMagnet(in text: String) -> String? {
        let ns = text as NSString
        guard let match = magnetPattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range).replacingOccurrences(of: "&amp;", with: "&")
    }

    static func parseDate(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let iso = try? Date(trimmed, strategy: .iso8601) { return iso }
        let iso2 = ISO8601DateFormatter()
        iso2.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso2.date(from: trimmed) { return d }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz",
                       "EEE, d MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z",
                       "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let d = formatter.date(from: trimmed) { return d }
        }
        return nil
    }

    static func stableID(guid: String?, link: String?, title: String, date: String?) -> String {
        if let guid, !guid.isEmpty { return guid }
        if let link, !link.isEmpty { return link }
        return "title:" + title + "|" + (date ?? "")
    }
}

private final class FeedParserDelegate: NSObject, XMLParserDelegate {
    let feedID: UUID
    var format: ParsedFeed.Format?
    var rejectedRoot = false
    var channelTitle: String?
    var items: [FeedItem] = []

    private var stack: [String] = []
    private var text = ""
    private var inItem = false
    private var current = ItemFields()

    struct ItemFields {
        var title = "", link: String?, guid: String?, pubDate: String?, summary: String?
        var enclosureURL: String?, enclosureType: String?, enclosureLength: Int64?
        var magnet: String?, infoHash: String?, contentLength: Int64?
    }

    init(feedID: UUID) { self.feedID = feedID }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        let name = elementName.lowercased()
        if stack.isEmpty {
            if name == "rss" || name == "rdf" { format = .rss }
            else if name == "feed" { format = .atom }
            else { rejectedRoot = true; parser.abortParsing(); return }
        }
        stack.append(name)
        text = ""

        if name == "item" || name == "entry" {
            inItem = true
            current = ItemFields()
            return
        }
        guard inItem else { return }
        switch name {
        case "enclosure":
            current.enclosureURL = attributes["url"]
            current.enclosureType = attributes["type"]
            current.enclosureLength = attributes["length"].flatMap { Int64($0) }
        case "link" where format == .atom:
            let rel = attributes["rel"]?.lowercased() ?? "alternate"
            let type = attributes["type"]?.lowercased()
            if let href = attributes["href"] {
                if rel == "enclosure" || type == "application/x-bittorrent" || href.lowercased().hasPrefix("magnet:") {
                    current.enclosureURL = href
                    current.enclosureType = type
                    current.enclosureLength = attributes["length"].flatMap { Int64($0) }
                } else if rel == "alternate" && current.link == nil {
                    current.link = href
                }
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if text.utf8.count < 64 * 1024 { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let s = String(data: CDATABlock, encoding: .utf8), text.utf8.count < 64 * 1024 { text += s }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        defer { if !stack.isEmpty { stack.removeLast() } }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""

        if !inItem {
            if name == "title", channelTitle == nil, stack.count <= 3 { channelTitle = value }
            return
        }
        switch name {
        case "item", "entry":
            finishItem()
            inItem = false
            if items.count >= FeedParser.maximumItems { parser.abortParsing() }
        case "title": current.title = value
        case "link":
            if format == .rss, !value.isEmpty { current.link = value }
        case "guid", "id": current.guid = value
        case "pubdate", "published", "updated", "date":
            if current.pubDate == nil || name == "published" { current.pubDate = value }
        case "description", "summary", "content":
            if current.summary == nil { current.summary = String(value.prefix(4096)) }
        case "magneturi": current.magnet = value
        case "infohash": current.infoHash = value.lowercased()
        case "contentlength", "size": current.contentLength = Int64(value)
        default: break
        }
    }

    private func finishItem() {
        var torrentURL: URL?
        var magnet = current.magnet
        if let enclosure = current.enclosureURL {
            if enclosure.lowercased().hasPrefix("magnet:") { magnet = magnet ?? enclosure }
            else { torrentURL = URL(string: enclosure) }
        }
        if magnet == nil, let link = current.link, link.lowercased().hasPrefix("magnet:") { magnet = link }
        if magnet == nil, let summary = current.summary { magnet = FeedParser.firstMagnet(in: summary) }
        if torrentURL == nil, let link = current.link, let url = URL(string: link), url.pathExtension.lowercased() == "torrent" {
            torrentURL = url
        }
        var infoHash = current.infoHash
        if infoHash == nil, let magnet, let parsed = try? MagnetLink(parsing: magnet) { infoHash = parsed.infoHashes.v1 ?? parsed.infoHashes.v2 }

        let linkURL = current.link.flatMap { $0.lowercased().hasPrefix("magnet:") ? nil : URL(string: $0) }
        let title = current.title.isEmpty ? String(localized: "Untitled item") : current.title
        items.append(FeedItem(
            id: FeedParser.stableID(guid: current.guid, link: current.link ?? current.enclosureURL, title: title, date: current.pubDate),
            feedID: feedID, title: title, link: linkURL, torrentURL: torrentURL, magnetURI: magnet,
            infoHash: infoHash, size: current.contentLength ?? current.enclosureLength,
            publishedDate: current.pubDate.flatMap(FeedParser.parseDate), summary: current.summary))
    }
}
