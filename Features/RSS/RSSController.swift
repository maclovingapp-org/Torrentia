import Foundation
import Observation
import TorrentiaDomain
import TorrentiaPersistence
import TorrentiaRemote

/// Persisted RSS configuration.
struct RSSDocument: Codable, Sendable, Equatable {
    var feeds: [RSSFeed] = []
    var rules: [AutomationRule] = []
}

/// Feed manager and automatic download rules. Feeds are fetched over HTTPS with an
/// ephemeral session; parsing happens off the main actor; nothing downloaded is executed.
@MainActor @Observable
final class RSSController {
    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private let document: JSONDocument<RSSDocument>
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let session: URLSession

    private(set) var feeds: [RSSFeed] = []
    private(set) var rules: [AutomationRule] = []
    private(set) var items: [UUID: [FeedItem]] = [:]
    private(set) var refreshing = Set<UUID>()
    private(set) var failures: [FeedFailure] = []
    private(set) var history = Set<String>()
    /// Items whose .torrent is being fetched right now, and how often fetching one has failed.
    @ObservationIgnored private var downloading = Set<String>()
    @ObservationIgnored private var downloadAttempts: [String: Int] = [:]
    static let maximumDownloadAttempts = 5

    init(app: AppModel) {
        self.app = app
        document = JSONDocument(store: AtomicFileStore(directory: app.environment.stateDirectory), name: "rss.json")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpCookieStorage = nil
        configuration.httpAdditionalHeaders = ["Accept": "application/rss+xml, application/atom+xml, application/xml;q=0.9, */*;q=0.5",
                                               "User-Agent": "Torrentia/\(app.version.marketing)"]
        session = URLSession(configuration: configuration)
        let loaded = document.load()
        feeds = loaded.value?.feeds ?? []
        rules = loaded.value?.rules ?? []
    }

    func start() {
        timer?.cancel()
        guard app.settings.rssEnabled else { return }
        Task {
            history = (try? await app.library.downloadHistoryKeys()) ?? []
            failures = (try? await app.library.failures(feedID: nil)) ?? []
        }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshDueFeeds()
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
            }
        }
    }

    func stop() { timer?.cancel(); timer = nil }

    private func save() {
        try? document.save(RSSDocument(feeds: feeds, rules: rules))
    }

    // MARK: Feeds

    enum FeedError: Error, LocalizedError {
        case insecure, duplicate
        var errorDescription: String? {
            switch self {
            case .insecure: String(localized: "Feeds must use HTTPS.")
            case .duplicate: String(localized: "That feed is already in your list.")
            }
        }
    }

    func addFeed(url: URL, name: String) throws -> RSSFeed {
        guard RSSFeed.isAllowedURL(url) || (app.environment.allowLocalFixtures && url.host() == "127.0.0.1") else { throw FeedError.insecure }
        guard !feeds.contains(where: { $0.url == url }) else { throw FeedError.duplicate }
        let feed = RSSFeed(name: name.isEmpty ? (url.host() ?? "Feed") : name, url: url)
        feeds.append(feed)
        save()
        Task { await refresh(feed.id) }
        return feed
    }

    func updateFeed(_ feed: RSSFeed) {
        guard let i = feeds.firstIndex(where: { $0.id == feed.id }) else { return }
        feeds[i] = feed
        save()
    }

    func removeFeed(_ id: UUID) {
        feeds.removeAll { $0.id == id }
        items.removeValue(forKey: id)
        for i in rules.indices { rules[i].feedIDs.remove(id) }
        save()
    }

    func refreshAll() async {
        for feed in feeds where feed.isEnabled { await refresh(feed.id) }
    }

    private func refreshDueFeeds() async {
        let now = Date()
        for feed in feeds where feed.isDue(now: now) { await refresh(feed.id) }
    }

    func refresh(_ id: UUID) async {
        guard var feed = feeds.first(where: { $0.id == id }), !refreshing.contains(id) else { return }
        refreshing.insert(id)
        defer { refreshing.remove(id) }
        do {
            var request = URLRequest(url: feed.url)
            if let etag = feed.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let modified = feed.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
            let (data, response) = try await BoundedDownload.data(for: request, session: session, limit: FeedParser.maximumFeedBytes)
            let http = response as? HTTPURLResponse
            if http?.statusCode == 304 {
                feed.lastRefreshed = Date()
                feed.lastError = nil
            } else {
                guard let http, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                let parsed = try await Task.detached(priority: .utility) { try FeedParser.parse(data: data, feedID: id) }.value
                items[id] = parsed.items
                feed.etag = http.value(forHTTPHeaderField: "ETag")
                feed.lastModified = http.value(forHTTPHeaderField: "Last-Modified")
                feed.lastRefreshed = Date()
                feed.lastError = nil
                if feed.name.isEmpty, let title = parsed.title { feed.name = title }
            }
            updateFeed(feed)
            // Rules only add torrents while RSS is switched on in Settings.
            if app.settings.rssEnabled { await runRules(dryRun: false) }
        } catch {
            let message = Redactor().redact(error.localizedDescription)
            feed.lastError = message
            feed.lastRefreshed = Date()
            updateFeed(feed)
            let failure = FeedFailure(feedID: id, date: Date(), message: message)
            failures.insert(failure, at: 0)
            try? await app.library.recordFailure(failure)
        }
    }

    func clearFailures(_ feedID: UUID?) {
        failures.removeAll { feedID == nil || $0.feedID == feedID }
        Task { try? await app.library.clearFailures(feedID: feedID) }
    }

    // MARK: Rules

    func saveRule(_ rule: AutomationRule) {
        if let i = rules.firstIndex(where: { $0.id == rule.id }) { rules[i] = rule } else { rules.append(rule) }
        save()
    }

    func deleteRule(_ id: UUID) {
        rules.removeAll { $0.id == id }
        save()
    }

    func moveRules(from source: IndexSet, to destination: Int) {
        rules.move(fromOffsets: source, toOffset: destination)
        save()
    }

    var allItems: [FeedItem] { items.values.flatMap { $0 } }

    /// Previews what one rule would match without adding anything.
    func preview(_ rule: AutomationRule) -> [(item: FeedItem, evaluation: RuleEvaluation)] {
        allItems.map { ($0, RuleMatcher.evaluate(rule, item: $0, history: history)) }
            .sorted { ($0.evaluation.matched ? 0 : 1, $0.item.title) < ($1.evaluation.matched ? 0 : 1, $1.item.title) }
    }

    /// Runs enabled rules in order. A dry run only reports what would be added.
    @discardableResult
    func runRules(dryRun: Bool) async -> [(rule: AutomationRule, item: FeedItem)] {
        let results = RuleMatcher.run(rules: rules, items: allItems, history: history)
        guard !dryRun else { return results.map { ($0.rule, $0.item) } }
        var recorded: [(key: String, ruleID: UUID?, title: String)] = []
        for result in results {
            guard let target = result.item.downloadTarget else { continue }
            let feedName = feeds.first { $0.id == result.item.feedID }?.name ?? "RSS"
            let options = AddTorrentController.RSSAddOptions(destinationBookmark: result.rule.destinationBookmarkKey,
                                                             labelIDs: result.rule.labelIDs, groupID: result.rule.groupID,
                                                             startMode: result.rule.startMode)
            switch target {
            case .magnet(let magnet): app.add.addMagnet(magnet, origin: .rss(feedName: feedName, options: options))
            case .remoteTorrent(let url):
                let key = result.evaluation.duplicateKey
                // Another feed's refresh may have handled this item while this loop was waiting.
                guard !history.contains(key), downloading.insert(key).inserted else { continue }
                defer { downloading.remove(key) }
                do {
                    let data = try await app.add.downloadTorrent(url)
                    let name = url.deletingPathExtension().lastPathComponent
                    app.add.addTorrentData(data, displayName: name.isEmpty ? result.item.title : name, origin: .rss(feedName: feedName, options: options))
                    downloadAttempts.removeValue(forKey: key)
                } catch {
                    // Not in the history yet, so the next refresh tries again. A link that never
                    // works is given up after a few tries.
                    downloadAttempts[key, default: 0] += 1
                    guard downloadAttempts[key, default: 0] >= Self.maximumDownloadAttempts || error is RemoteActionError else { continue }
                    downloadAttempts.removeValue(forKey: key)
                    app.add.importFailed(String(localized: "The torrent couldn’t be downloaded from \(url.host() ?? "the server")."),
                                         detail: "\(Redactor().redact(url: url)): \(error.localizedDescription)")
                    history.insert(key)
                    recorded.append((key, result.rule.id, result.item.title))
                    continue
                }
            case .localFile: continue
            }
            history.insert(result.evaluation.duplicateKey)
            recorded.append((result.evaluation.duplicateKey, result.rule.id, result.item.title))
            if let hash = result.item.infoHash {
                history.insert("hash:" + hash)
                recorded.append(("hash:" + hash, result.rule.id, result.item.title))
            }
            if var rule = rules.first(where: { $0.id == result.rule.id }) {
                rule.lastMatched = Date()
                saveRule(rule)
            }
            if app.settings.notifyOnRSSDownload {
                app.notifications.post(title: String(localized: "RSS: added a torrent"), body: result.item.title, torrent: nil)
            }
            await app.library.audit(AuditEntry(category: .automation, event: "rss-added", detail: "\(result.rule.name): \(result.item.title)", succeeded: true))
        }
        if !recorded.isEmpty { try? await app.library.recordDownloads(recorded) }
        return results.map { ($0.rule, $0.item) }
    }

    func clearHistory(ruleID: UUID?) {
        Task {
            try? await app.library.clearDownloadHistory(ruleID: ruleID)
            history = (try? await app.library.downloadHistoryKeys()) ?? []
        }
    }
}
