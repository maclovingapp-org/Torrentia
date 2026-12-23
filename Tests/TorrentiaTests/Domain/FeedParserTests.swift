import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("RSS and Atom parsing")
struct FeedParserTests {
    private let feedID = UUID()
    private let hash = Sample.v1

    private func parse(_ xml: String) throws -> ParsedFeed {
        try FeedParser.parse(data: Data(xml.utf8), feedID: feedID)
    }

    // MARK: RSS 2.0

    private var rss: String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:torrent="http://xmlns.ezrss.it/0.1/">
          <channel>
            <title>Example Feed</title>
            <link>https://example.com</link>
            <description>Channel description</description>
            <item>
              <title><![CDATA[Show S01E02 1080p & more]]></title>
              <link>https://example.com/details/1</link>
              <guid isPermaLink="false">item-1</guid>
              <pubDate>Mon, 06 May 2024 10:00:00 +0000</pubDate>
              <enclosure url="https://example.com/dl/1.torrent" length="123456" type="application/x-bittorrent"/>
            </item>
            <item>
              <title>Namespaced</title>
              <torrent:magnetURI><![CDATA[magnet:?xt=urn:btih:\(hash.uppercased())&dn=Namespaced]]></torrent:magnetURI>
              <torrent:infoHash>\(hash.uppercased())</torrent:infoHash>
              <torrent:contentLength>999</torrent:contentLength>
            </item>
            <item>
              <title>Magnet in description</title>
              <description>Get it: magnet:?xt=urn:btih:\(hash)&amp;dn=Desc&amp;tr=udp%3A%2F%2Ft.example%3A80 now</description>
              <pubDate>Tue, 7 May 2024 08:30:00 GMT</pubDate>
            </item>
          </channel>
        </rss>
        """
    }

    @Test("RSS 2.0 channel, enclosure, guid and dates")
    func rssBasics() throws {
        let feed = try parse(rss)
        #expect(feed.format == .rss)
        #expect(feed.title == "Example Feed")
        #expect(feed.items.count == 3)

        let first = feed.items[0]
        #expect(first.id == "item-1")
        #expect(first.feedID == feedID)
        #expect(first.title == "Show S01E02 1080p & more")
        #expect(first.link == URL(string: "https://example.com/details/1"))
        #expect(first.torrentURL == URL(string: "https://example.com/dl/1.torrent"))
        #expect(first.size == 123_456)
        #expect(first.publishedDate == Sample.date(2024, 5, 6, 10))
        #expect(first.magnetURI == nil)
        #expect(first.downloadTarget == .remoteTorrent(URL(string: "https://example.com/dl/1.torrent")!))
    }

    @Test("torrent: namespace elements provide magnet, hash and size")
    func namespacedElements() throws {
        let item = try parse(rss).items[1]
        #expect(item.magnetURI == "magnet:?xt=urn:btih:\(hash.uppercased())&dn=Namespaced")
        #expect(item.infoHash == hash)
        #expect(item.size == 999)
        #expect(item.id == "title:Namespaced|")
        guard case .magnet(let magnet)? = item.downloadTarget else { Issue.record("expected a magnet"); return }
        #expect(magnet.displayName == "Namespaced")
    }

    @Test("A magnet inside the description is found, with &amp; decoded")
    func magnetInDescription() throws {
        let item = try parse(rss).items[2]
        #expect(item.magnetURI == "magnet:?xt=urn:btih:\(hash)&dn=Desc&tr=udp%3A%2F%2Ft.example%3A80")
        #expect(item.infoHash == hash)
        #expect(item.publishedDate == Sample.date(2024, 5, 7, 8, 30))
        #expect(item.summary?.hasPrefix("Get it:") == true)
    }

    @Test("Double-escaped HTML in a description still yields a clean magnet")
    func doubleEscapedMagnet() throws {
        let xml = """
        <rss><channel><item><title>HTML</title>
        <description>&lt;a href="magnet:?xt=urn:btih:\(hash)&amp;amp;dn=X"&gt;link&lt;/a&gt;</description>
        </item></channel></rss>
        """
        #expect(try parse(xml).items.first?.magnetURI == "magnet:?xt=urn:btih:\(hash)&dn=X")
        #expect(FeedParser.firstMagnet(in: "no magnets here") == nil)
    }

    @Test("A .torrent link doubles as the torrent URL; a magnet link is not a web link")
    func linkFallbacks() throws {
        let xml = """
        <rss><channel>
          <item><title>A</title><link>https://example.com/a.torrent</link></item>
          <item><title>B</title><link>magnet:?xt=urn:btih:\(hash)</link></item>
        </channel></rss>
        """
        let items = try parse(xml).items
        #expect(items[0].torrentURL == URL(string: "https://example.com/a.torrent"))
        #expect(items[0].id == "https://example.com/a.torrent")
        #expect(items[1].magnetURI == "magnet:?xt=urn:btih:\(hash)")
        #expect(items[1].link == nil)
        #expect(items[1].infoHash == hash)
    }

    @Test("Items without a title get a placeholder")
    func untitled() throws {
        let item = try #require(try parse("<rss><channel><item><guid>g</guid></item></channel></rss>").items.first)
        #expect(!item.title.isEmpty)
        #expect(item.id == "g")
    }

    // MARK: Atom and RDF

    @Test("Atom entries: enclosure links, alternate links, published beats updated")
    func atom() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Atom Feed</title>
          <updated>2024-05-03T00:00:00Z</updated>
          <entry>
            <title>Entry One</title>
            <id>urn:uuid:1</id>
            <link rel="alternate" href="https://example.com/entry/1"/>
            <link rel="enclosure" type="application/x-bittorrent" href="https://example.com/1.torrent" length="2048"/>
            <updated>2024-05-02T12:00:00Z</updated>
            <published>2024-05-01T12:00:00Z</published>
            <summary>First entry</summary>
          </entry>
          <entry>
            <title>Entry Two</title>
            <link href="https://example.com/2.torrent" type="application/x-bittorrent"/>
            <updated>2024-05-03T12:00:00.123Z</updated>
          </entry>
          <entry>
            <title>Entry Three</title>
            <link href="https://example.com/three"/>
            <link href="magnet:?xt=urn:btih:\(hash)&amp;dn=Three"/>
          </entry>
        </feed>
        """
        let feed = try parse(xml)
        #expect(feed.format == .atom)
        #expect(feed.title == "Atom Feed")
        #expect(feed.items.count == 3)

        let one = feed.items[0]
        #expect(one.id == "urn:uuid:1")
        #expect(one.link == URL(string: "https://example.com/entry/1"))
        #expect(one.torrentURL == URL(string: "https://example.com/1.torrent"))
        #expect(one.size == 2_048)
        #expect(one.publishedDate == Sample.date(2024, 5, 1, 12))
        #expect(one.summary == "First entry")

        let two = feed.items[1]
        #expect(two.torrentURL == URL(string: "https://example.com/2.torrent"))
        #expect(two.link == nil)
        #expect(two.id == "https://example.com/2.torrent")
        let expected2 = Sample.date(2024, 5, 3, 12).addingTimeInterval(0.123)
        #expect(abs((two.publishedDate ?? .distantPast).timeIntervalSince(expected2)) < 0.001)

        let three = feed.items[2]
        #expect(three.link == URL(string: "https://example.com/three"))
        #expect(three.magnetURI == "magnet:?xt=urn:btih:\(hash)&dn=Three")
        #expect(three.id == "https://example.com/three")
    }

    @Test("RSS 1.0 (RDF) feeds are read as RSS")
    func rdf() throws {
        let xml = """
        <?xml version="1.0"?>
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/"
                 xmlns:dc="http://purl.org/dc/elements/1.1/">
          <channel><title>RDF Feed</title></channel>
          <item>
            <title>RDF item</title>
            <link>https://example.com/r.torrent</link>
            <dc:date>2024-05-01T00:00:00Z</dc:date>
          </item>
        </rdf:RDF>
        """
        let feed = try parse(xml)
        #expect(feed.format == .rss)
        #expect(feed.title == "RDF Feed")
        #expect(feed.items.first?.torrentURL == URL(string: "https://example.com/r.torrent"))
        #expect(feed.items.first?.publishedDate == Sample.date(2024, 5, 1))
    }

    // MARK: Dates and ids

    @Test("Date formats", arguments: [
        ("Mon, 06 May 2024 10:00:00 +0000", 1_714_989_600.0),
        ("Mon, 6 May 2024 10:00:00 GMT", 1_714_989_600),
        ("06 May 2024 12:00:00 +0200", 1_714_989_600),
        ("Mon, 06 May 2024 10:00 +0000", 1_714_989_600),
        ("  Mon, 06 May 2024 05:00:00 EST  ", 1_714_989_600),
        ("2024-05-06T10:00:00Z", 1_714_989_600),
        ("2024-05-06T12:00:00+02:00", 1_714_989_600),
        ("2024-05-06T10:00:00.250Z", 1_714_989_600.25),
        ("2024-05-06 10:00:00", 1_714_989_600),
        ("2024-05-06", 1_714_953_600),
    ])
    func dates(text: String, epoch: Double) throws {
        let date = try #require(FeedParser.parseDate(text))
        #expect(abs(date.timeIntervalSince1970 - epoch) < 0.001)
    }

    @Test("Unparseable dates are nil", arguments: ["", "yesterday", "32 Foo 2024", "2024-13-45"])
    func badDates(text: String) {
        #expect(FeedParser.parseDate(text) == nil)
    }

    @Test("Stable ids prefer guid, then link, then title and date")
    func stableIDs() {
        #expect(FeedParser.stableID(guid: "g", link: "l", title: "t", date: "d") == "g")
        #expect(FeedParser.stableID(guid: "", link: "l", title: "t", date: "d") == "l")
        #expect(FeedParser.stableID(guid: nil, link: nil, title: "t", date: "d") == "title:t|d")
        #expect(FeedParser.stableID(guid: nil, link: "", title: "t", date: nil) == "title:t|")
    }

    @Test("Items without guid or link are distinguished by date")
    func titleDateIDs() throws {
        let xml = """
        <rss><channel>
          <item><title>Same</title><pubDate>Mon, 06 May 2024 10:00:00 +0000</pubDate></item>
          <item><title>Same</title><pubDate>Tue, 07 May 2024 10:00:00 +0000</pubDate></item>
        </channel></rss>
        """
        let ids = try parse(xml).items.map(\.id)
        #expect(ids.count == 2)
        #expect(Set(ids).count == 2)
    }

    // MARK: Limits and errors

    @Test("Feeds are truncated to the maximum item count")
    func maximumItems() throws {
        let items = (0..<(FeedParser.maximumItems + 5)).map { "<item><title>Item \($0)</title><guid>\($0)</guid></item>" }.joined()
        let feed = try parse("<rss><channel>\(items)</channel></rss>")
        #expect(feed.items.count == FeedParser.maximumItems)
        #expect(feed.items.last?.id == "\(FeedParser.maximumItems - 1)")
    }

    @Test("Feeds over 16 MB are rejected before parsing")
    func tooLarge() {
        #expect(throws: FeedParser.ParseError.tooLarge) {
            try FeedParser.parse(data: Data(count: FeedParser.maximumFeedBytes + 1), feedID: feedID)
        }
    }

    @Test("XML that isn't a feed is reported as such", arguments: [
        "<html><body><p>Login required</p></body></html>",
        "<?xml version=\"1.0\"?><opml version=\"2.0\"><body/></opml>",
        "<channel><item><title>no root</title></item></channel>",
    ])
    func notAFeed(xml: String) {
        #expect(throws: FeedParser.ParseError.notAFeed) { try parse(xml) }
    }

    @Test("Malformed XML without any items is an error")
    func malformed() {
        for xml in ["", "not xml at all", "<rss><channel><title>x</ti", "<rss><channel><item><title>A</title>"] {
            let error = #expect(throws: FeedParser.ParseError.self) { try parse(xml) }
            if case .malformed? = error {} else { Issue.record("expected .malformed for \(xml), got \(String(describing: error))") }
        }
    }

    @Test("A truncated feed keeps the items parsed before the error")
    func truncated() throws {
        let xml = "<rss><channel><item><title>A</title><link>https://x.example/a.torrent</link></item><item><title>B"
        let feed = try parse(xml)
        #expect(feed.items.map(\.title) == ["A"])
    }

    @Test("External entities are never resolved (XXE)")
    func externalEntities() throws {
        let tmp = TemporaryDirectory()
        defer { tmp.remove() }
        let secretFile = tmp.child("secret.txt")
        let secret = "TOP-SECRET-\(UUID().uuidString)"
        try secret.write(to: secretFile, atomically: true, encoding: .utf8)

        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE rss [ <!ENTITY xxe SYSTEM "\(secretFile.absoluteString)"> ]>
        <rss version="2.0"><channel><title>T &xxe;</title>
          <item><title>Item &xxe;</title><description>&xxe;</description><guid>&xxe;</guid>
            <link>https://example.com/a.torrent</link></item>
        </channel></rss>
        """
        do {
            let feed = try parse(xml)
            #expect(feed.title?.contains(secret) != true)
            for item in feed.items {
                let fields = [item.id, item.title, item.summary ?? "", item.link?.absoluteString ?? "", item.magnetURI ?? ""]
                for field in fields { #expect(!field.contains(secret)) }
            }
        } catch {
            #expect(!String(describing: error).contains(secret))
        }
    }

    @Test("Every parse error has a description")
    func errorDescriptions() {
        for error in [FeedParser.ParseError.tooLarge, .notAFeed, .malformed("detail")] {
            #expect(error.errorDescription?.isEmpty == false)
        }
    }
}

@Suite("Feed models")
struct FeedModelTests {
    private let feedID = UUID()

    @Test("A valid magnet wins over a torrent URL")
    func magnetFirst() {
        let item = FeedItem(id: "1", feedID: feedID, title: "T", torrentURL: URL(string: "https://x.example/a.torrent"),
                            magnetURI: "magnet:?xt=urn:btih:\(Sample.v1)")
        guard case .magnet? = item.downloadTarget else { Issue.record("expected magnet"); return }
    }

    @Test("An invalid magnet falls back to the torrent URL, then to a .torrent link")
    func fallbacks() {
        let torrent = URL(string: "http://x.example/a.torrent")!
        let withURL = FeedItem(id: "1", feedID: feedID, title: "T", torrentURL: torrent, magnetURI: "magnet:?dn=broken")
        #expect(withURL.downloadTarget == .remoteTorrent(torrent))

        let link = URL(string: "https://x.example/b.TORRENT")!
        let ftp = FeedItem(id: "2", feedID: feedID, title: "T", link: link, torrentURL: URL(string: "ftp://x.example/c.torrent"))
        #expect(ftp.downloadTarget == .remoteTorrent(link))

        let page = FeedItem(id: "3", feedID: feedID, title: "T", link: URL(string: "https://x.example/page"))
        #expect(page.downloadTarget == nil)
        #expect(FeedItem(id: "4", feedID: feedID, title: "T").downloadTarget == nil)
    }

    @Test("Only HTTPS feeds are allowed, except loopback HTTP", arguments: [
        ("https://example.com/feed.xml", true),
        ("HTTPS://EXAMPLE.COM/feed", true),
        ("http://example.com/feed.xml", false),
        ("http://localhost:8080/feed", true),
        ("http://127.0.0.1/feed", true),
        ("http://[::1]:8080/feed", true),
        ("http://127.0.0.2/feed", false),
        ("http://localhost.evil.example/feed", false),
        ("ftp://example.com/feed", false),
        ("file:///tmp/feed.xml", false),
        ("feed://example.com/rss", false),
    ])
    func allowedURLs(text: String, allowed: Bool) throws {
        #expect(RSSFeed.isAllowedURL(try #require(URL(string: text))) == allowed)
    }

    @Test("Refresh is due after the interval, never when disabled")
    func isDue() {
        let now = Sample.date(2024, 6, 1, 12)
        let url = URL(string: "https://example.com/feed")!
        #expect(RSSFeed(name: "F", url: url).isDue(now: now))
        #expect(!RSSFeed(name: "F", url: url, isEnabled: false).isDue(now: now))
        #expect(!RSSFeed(name: "F", url: url, refreshIntervalMinutes: 30, lastRefreshed: now.addingTimeInterval(-29 * 60)).isDue(now: now))
        #expect(RSSFeed(name: "F", url: url, refreshIntervalMinutes: 30, lastRefreshed: now.addingTimeInterval(-30 * 60)).isDue(now: now))
    }

    @Test("Refresh intervals are at least five minutes")
    func minimumInterval() {
        let url = URL(string: "https://example.com/feed")!
        #expect(RSSFeed(name: "F", url: url, refreshIntervalMinutes: 1).refreshIntervalMinutes == 5)
        #expect(RSSFeed(name: "F", url: url, refreshIntervalMinutes: -10).refreshIntervalMinutes == 5)
        #expect(RSSFeed(name: "F", url: url, refreshIntervalMinutes: 60).refreshIntervalMinutes == 60)
    }
}
