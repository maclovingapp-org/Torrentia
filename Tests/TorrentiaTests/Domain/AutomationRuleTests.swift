import Foundation
import Testing
@testable import TorrentiaDomain

private func episodeInfo(_ season: Int, _ episodes: Int...) -> EpisodeInfo {
    EpisodeInfo(season: season, episodes: episodes, airDate: nil)
}

@Suite("Episode parsing")
struct EpisodeParserTests {
    @Test("Season/episode notations", arguments: [
        ("Show.Name.S01E02.1080p.WEB", episodeInfo(1, 2)),
        ("show name s1e2 720p", episodeInfo(1, 2)),
        ("Show S01 E02", episodeInfo(1, 2)),
        ("Show S01E02E03 1080p", episodeInfo(1, 2, 3)),
        ("Show S01E02-E05 Pack", episodeInfo(1, 2, 3, 4, 5)),
        ("Show S01E02-05", episodeInfo(1, 2, 3, 4, 5)),
        ("Show S10E100", episodeInfo(10, 100)),
        ("Show 1x02 HDTV", episodeInfo(1, 2)),
        ("Show 12x103", episodeInfo(12, 103)),
        ("Show 1x02-03", episodeInfo(1, 2, 3)),
        ("Show Season 1 Episode 2", episodeInfo(1, 2)),
        ("Show.Season.3.Episode.14.720p", episodeInfo(3, 14)),
        ("Show S01E05-E03", episodeInfo(1, 5)),            // reversed range keeps the first episode
    ])
    func episodes(title: String, expected: EpisodeInfo) throws {
        let info = try #require(EpisodeParser.parse(title))
        #expect(info == expected)
        #expect(!info.isSeasonPack)
    }

    @Test("Keys identify episodes for duplicate suppression")
    func keys() {
        #expect(EpisodeParser.parse("Show S01E02")?.key == "s01e02")
        #expect(EpisodeParser.parse("Show S01E02E03")?.key == "s01e02+s01e03")
        #expect(EpisodeParser.parse("Show 1x02")?.key == EpisodeParser.parse("Show S01E02 1080p")?.key)
        #expect(EpisodeParser.parse("Show S02 Complete")?.key == "s02")
        #expect(EpisodeInfo(season: nil, episodes: [], airDate: nil).key == nil)
    }

    @Test("Date-based episodes", arguments: [
        ("Daily Show 2024.05.01 Guest", "2024-05-01"),
        ("News 2024-12-31 720p", "2024-12-31"),
        ("Talk 1999 01 15", "1999-01-15"),
    ])
    func dateBased(title: String, date: String) throws {
        let info = try #require(EpisodeParser.parse(title))
        #expect(info.airDate == date)
        #expect(info.season == nil)
        #expect(info.key == date)
        #expect(!info.isSeasonPack)
    }

    @Test("Season packs", arguments: [
        ("Show S02 Complete 1080p", 2),
        ("Show.S03.1080p.BluRay", 3),
        ("Show Season 4 Complete", 4),
        ("Show Season.5", 5),
    ])
    func seasonPacks(title: String, season: Int) throws {
        let info = try #require(EpisodeParser.parse(title))
        #expect(info.season == season)
        #expect(info.episodes.isEmpty)
        #expect(info.isSeasonPack)
    }

    @Test("Titles that aren't episodes", arguments: [
        "Ubuntu 24.04 Desktop amd64", "Big Buck Bunny 1080p", "Movie 2019 1080p x264", "Album - 320kbps",
        "Resolution 1920x1080 test", "2024.13.01 Not A Date", "Series", "",
    ])
    func notEpisodes(title: String) {
        #expect(EpisodeParser.parse(title) == nil)
    }
}

@Suite("Episode filters")
struct EpisodeFilterTests {
    @Test("Parsing each segment form", arguments: [
        ("3", [EpisodeFilter.Segment.season(3)]),
        ("2x05", [.range(season: 2, first: 5, last: 5)]),
        ("1x01-1x10", [.range(season: 1, first: 1, last: 10)]),
        ("1x01-10", [.range(season: 1, first: 1, last: 10)]),
        ("4x-", [.from(season: 4, episode: 1)]),
        ("4x", [.from(season: 4, episode: 1)]),
        ("4x06-", [.from(season: 4, episode: 6)]),
        ("0x00", [.range(season: 0, first: 0, last: 0)]),
        (" 1X01-1X03 ", [.range(season: 1, first: 1, last: 3)]),
    ])
    func segments(text: String, expected: [EpisodeFilter.Segment]) throws {
        #expect(try #require(EpisodeFilter(text)).segments == expected)
    }

    @Test("Multiple segments are separated by semicolons")
    func multiple() throws {
        let filter = try #require(EpisodeFilter("1x01-1x10; 2x05; 3; 4x-;"))
        #expect(filter.segments == [
            .range(season: 1, first: 1, last: 10), .range(season: 2, first: 5, last: 5), .season(3), .from(season: 4, episode: 1),
        ])
    }

    @Test("Empty text matches everything")
    func empty() throws {
        for text in ["", " ", ";;", " ; "] {
            let filter = try #require(EpisodeFilter(text))
            #expect(filter.segments.isEmpty)
            #expect(filter.matches(nil))
            #expect(filter.matches(EpisodeInfo(season: nil, episodes: [], airDate: "2024-01-01")))
        }
    }

    @Test("Invalid text is rejected", arguments: [
        "abc", "x5", "1y2", "3-5", "-5", "1x05-1x03", "1x05-2x10", "1x01-abc", "1x01-1x", "2x05; nonsense", "1xx2", "-1",
    ])
    func invalid(text: String) {
        #expect(EpisodeFilter(text) == nil)
    }

    private func info(_ season: Int, _ episodes: Int...) -> EpisodeInfo {
        EpisodeInfo(season: season, episodes: episodes, airDate: nil)
    }

    @Test("A whole season matches its episodes and packs only")
    func season() throws {
        let filter = try #require(EpisodeFilter("3"))
        #expect(filter.matches(info(3, 1)))
        #expect(filter.matches(info(3)))
        #expect(!filter.matches(info(4, 1)))
        #expect(!filter.matches(EpisodeInfo(season: nil, episodes: [], airDate: "2024-01-01")))
        #expect(!filter.matches(nil))
    }

    @Test("Ranges need every episode inside the range")
    func ranges() throws {
        let filter = try #require(EpisodeFilter("1x01-10"))
        #expect(filter.matches(info(1, 1)))
        #expect(filter.matches(info(1, 10)))
        #expect(filter.matches(info(1, 9, 10)))
        #expect(!filter.matches(info(1, 11)))
        #expect(!filter.matches(info(1, 10, 11)))
        #expect(!filter.matches(info(1)))            // a season pack isn't inside an episode range
        #expect(!filter.matches(info(2, 5)))
    }

    @Test("Open-ended filters include later seasons")
    func openEnded() throws {
        let fromSix = try #require(EpisodeFilter("4x06-"))
        #expect(fromSix.matches(info(4, 6)))
        #expect(fromSix.matches(info(4, 20)))
        #expect(!fromSix.matches(info(4, 5)))
        #expect(!fromSix.matches(info(4, 5, 6, 7)))
        #expect(fromSix.matches(info(5, 1)))
        #expect(fromSix.matches(info(5)))
        #expect(!fromSix.matches(info(4)))           // S04 pack contains episodes before 6
        #expect(!fromSix.matches(info(3, 9)))

        let wholeSeason = try #require(EpisodeFilter("4x-"))
        #expect(wholeSeason.matches(info(4)))
        #expect(wholeSeason.matches(info(4, 1)))
        #expect(!wholeSeason.matches(info(3, 99)))
    }

    @Test("Any matching segment is enough")
    func anySegment() throws {
        let filter = try #require(EpisodeFilter("1x01-1x03; 2x05"))
        #expect(filter.matches(info(1, 2)))
        #expect(filter.matches(info(2, 5)))
        #expect(!filter.matches(info(2, 4)))
    }
}

@Suite("Automation rule matching")
struct AutomationRuleTests {
    private let feedA = UUID()
    private let feedB = UUID()

    private func item(_ title: String, id: String? = nil, feed: UUID? = nil, size: Int64? = nil, hash: String? = nil,
                      date: Date? = nil, downloadable: Bool = true) -> FeedItem {
        FeedItem(id: id ?? title, feedID: feed ?? feedA, title: title,
                 torrentURL: downloadable ? URL(string: "https://example.com/item.torrent") : nil,
                 infoHash: hash, size: size, publishedDate: date)
    }

    private func rule(_ pattern: String = "", kind: AutomationRule.MatchKind = .plain, enabled: Bool = true,
                      configure: (inout AutomationRule) -> Void = { _ in }) -> AutomationRule {
        var r = AutomationRule(name: "Rule", isEnabled: enabled, matchKind: kind, pattern: pattern)
        configure(&r)
        return r
    }

    private func matches(_ rule: AutomationRule, _ item: FeedItem, history: Set<String> = []) -> Bool {
        RuleMatcher.evaluate(rule, item: item, history: history).matched
    }

    // MARK: Age

    @Test("An age limit skips items published too long ago and ignores unknown dates")
    func ageLimit() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let r = rule("Show") { $0.maximumAgeDays = 30 }
        let fresh = item("Show S01E01", date: now.addingTimeInterval(-5 * 86_400))
        let old = item("Show S01E02", date: now.addingTimeInterval(-45 * 86_400))
        let undated = item("Show S01E03")
        #expect(RuleMatcher.evaluate(r, item: fresh, history: [], now: now).matched)
        #expect(!RuleMatcher.evaluate(r, item: old, history: [], now: now).matched)
        let unknown = RuleMatcher.evaluate(r, item: undated, history: [], now: now)
        #expect(unknown.matched)
        #expect(unknown.reasons.contains { $0.contains("age limit not applied") })
        #expect(RuleMatcher.evaluate(rule("Show"), item: old, history: [], now: now).matched)   // no limit set
    }

    @Test("Rules saved before the age limit existed still decode")
    func ageLimitDecodesFromOlderRules() throws {
        var encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rule("Show"))) as! [String: Any]
        encoded.removeValue(forKey: "maximumAgeDays")
        let decoded = try JSONDecoder().decode(AutomationRule.self, from: JSONSerialization.data(withJSONObject: encoded))
        #expect(decoded.maximumAgeDays == nil)
    }

    // MARK: Patterns

    @Test("Plain patterns match substrings, ignoring case and diacritics by default")
    func plain() {
        #expect(matches(rule("my show"), item("My Show S01E01 1080p")))
        #expect(matches(rule("cafe"), item("Café Society S01E01")))
        #expect(!matches(rule("other show"), item("My Show S01E01")))
        #expect(matches(rule("  My Show  "), item("My Show S01E01")))      // pattern is trimmed
    }

    @Test("Case-sensitive rules respect case")
    func caseSensitive() {
        let sensitive = rule("Show") { $0.caseSensitive = true }
        #expect(matches(sensitive, item("My Show S01E01")))
        #expect(!matches(sensitive, item("my show S01E01")))
        let words = rule("show") { $0.caseSensitive = true; $0.mustContain = ["WEB"] }
        #expect(!matches(words, item("show S01E01 web")))
    }

    @Test("Glob patterns support * and ?, and escape everything else", arguments: [
        ("My Show*1080p*", "My Show S01E01 1080p WEB"),
        ("?y Show*", "My Show S01E01"),
        ("*Show (US)*", "The Show (US) S01E01"),
        ("*S01E0?*", "Show S01E05 720p"),
        ("*.[a]*", "file.[a].mkv"),
        ("*", "anything at all"),
    ])
    func globMatches(pattern: String, title: String) {
        #expect(matches(rule(pattern, kind: .glob), item(title)))
    }

    @Test("Glob patterns are anchored at both ends", arguments: [
        ("Show*", "My Show S01E01"),
        ("*S01E0?*", "Show S01E10 720p"),
        ("My Show", "My Show S01E01"),
        ("*.[a]*", "file.a.mkv"),
        ("S01E01?", "S01E01"),
    ])
    func globMisses(pattern: String, title: String) {
        #expect(!matches(rule(pattern, kind: .glob), item(title)))
    }

    @Test("Glob case sensitivity")
    func globCase() {
        #expect(matches(rule("*show*", kind: .glob), item("My SHOW")))
        #expect(!matches(rule("*show*", kind: .glob) { $0.caseSensitive = true }, item("My SHOW")))
    }

    @Test("Regular expressions")
    func regex() {
        #expect(matches(rule(#"S0[1-3]E\d+"#, kind: .regex), item("Show s02e10 720p")))
        #expect(!matches(rule(#"S0[1-3]E\d+"#, kind: .regex) { $0.caseSensitive = true }, item("Show s02e10 720p")))
        #expect(!matches(rule(#"^Show"#, kind: .regex), item("My Show")))
        let invalid = RuleMatcher.evaluate(rule("([", kind: .regex), item: item("Anything"), history: [])
        #expect(!invalid.matched)
        #expect(invalid.reasons.last == "Invalid regular expression")
    }

    @Test("An empty pattern relies on required words")
    func emptyPattern() {
        #expect(matches(rule { $0.mustContain = ["1080p"] }, item("Anything 1080p")))
        #expect(!matches(rule { $0.mustContain = ["1080p"] }, item("Anything 720p")))
    }

    // MARK: Words, qualities, episodes, sizes

    @Test("Required and excluded words")
    func words() {
        let r = rule("show") { $0.mustContain = ["1080p", "", "web"]; $0.mustNotContain = ["CAM", ""] }
        #expect(matches(r, item("Show S01E01 1080p WEB")))
        #expect(!matches(r, item("Show S01E01 720p WEB")))
        #expect(!matches(r, item("Show S01E01 1080p WEB CAM")))
        let evaluation = RuleMatcher.evaluate(r, item: item("Show S01E01 720p WEB"), history: [])
        #expect(evaluation.reasons.last?.contains("1080p") == true)
    }

    @Test("Qualities: any listed quality must appear")
    func qualities() {
        let r = rule("show") { $0.qualities = ["720p", "1080p"] }
        #expect(matches(r, item("Show S01E01 1080P")))
        #expect(matches(r, item("Show S01E01 720p")))
        #expect(!matches(r, item("Show S01E01 2160p")))
        #expect(!matches(r, item("Show S01E01")))
    }

    @Test("Episode filters apply to parsed titles")
    func episodeFilter() {
        let r = rule("show") { $0.episodeFilterText = "2x03-2x05" }
        #expect(matches(r, item("Show S02E04")))
        #expect(!matches(r, item("Show S02E06")))
        #expect(!matches(r, item("Show 2024.01.01")))
        #expect(RuleMatcher.evaluate(r, item: item("Show S02E04"), history: []).reasons.contains("Episode is in range"))
    }

    @Test("Size limits are inclusive; unknown sizes are noted, not rejected")
    func sizes() {
        let r = rule("show") { $0.minimumSize = 1_000; $0.maximumSize = 2_000 }
        #expect(matches(r, item("Show", size: 1_000)))
        #expect(matches(r, item("Show", size: 2_000)))
        #expect(!matches(r, item("Show", size: 999)))
        #expect(!matches(r, item("Show", size: 2_001)))
        let unknown = RuleMatcher.evaluate(r, item: item("Show"), history: [])
        #expect(unknown.matched)
        #expect(unknown.reasons.contains("Size unknown; size limits not applied"))
    }

    @Test("Rules only watch their feeds; items need something to download")
    func feedsAndTargets() {
        let r = rule("show") { $0.feedIDs = [feedA] }
        #expect(matches(r, item("Show", feed: feedA)))
        #expect(!matches(r, item("Show", feed: feedB)))
        #expect(matches(rule("show"), item("Show", feed: feedB)))
        #expect(!matches(rule("show"), item("Show", downloadable: false)))
        let magnetOnly = FeedItem(id: "m", feedID: feedA, title: "Show", magnetURI: "magnet:?xt=urn:btih:\(Sample.v1)")
        #expect(matches(rule("show"), magnetOnly))
    }

    // MARK: Duplicates

    @Test("Episode keys suppress duplicates per rule")
    func episodeDuplicates() {
        let r = rule("show")
        let evaluation = RuleMatcher.evaluate(r, item: item("Show S01E01 720p"), history: [])
        #expect(evaluation.duplicateKey == "rule:\(r.id.uuidString)|ep:s01e01")
        let again = RuleMatcher.evaluate(r, item: item("Show 1x01 1080p"), history: [evaluation.duplicateKey])
        #expect(!again.matched)
        #expect(again.isDuplicate)
        // Another rule has its own history.
        #expect(matches(rule("show"), item("Show 1x01 1080p"), history: [evaluation.duplicateKey]))
    }

    @Test("Without episode suppression, the info hash or the item id is the key")
    func hashAndItemKeys() {
        let r = rule("show") { $0.suppressDuplicateEpisodes = false }
        let hashed = item("Show S01E01", hash: Sample.v1)
        #expect(RuleMatcher.evaluate(r, item: hashed, history: []).duplicateKey == "hash:\(Sample.v1)")
        #expect(RuleMatcher.evaluate(r, item: hashed, history: ["hash:\(Sample.v1)"]).isDuplicate)
        let plain = item("Show S01E01", id: "guid-7")
        #expect(RuleMatcher.evaluate(r, item: plain, history: []).duplicateKey == "item:guid-7")
        #expect(RuleMatcher.evaluate(r, item: plain, history: ["item:guid-7"]).isDuplicate)
        // Non-episode titles fall back to the hash even with suppression on.
        #expect(RuleMatcher.evaluate(rule("movie"), item: item("Movie 1080p", hash: Sample.v1), history: []).duplicateKey == "hash:\(Sample.v1)")
    }

    @Test("A known info hash is a duplicate even when the key is an episode")
    func globalHash() {
        let evaluation = RuleMatcher.evaluate(rule("show"), item: item("Show S01E01", hash: Sample.v1), history: ["hash:\(Sample.v1)"])
        #expect(evaluation.isDuplicate)
        #expect(!evaluation.matched)
    }

    // MARK: Running rule lists

    @Test("First matching rule wins")
    func firstRuleWins() {
        let first = rule("show"), second = rule("s01")
        let results = RuleMatcher.run(rules: [first, second], items: [item("Show S01E01")], history: [])
        #expect(results.count == 1)
        #expect(results.first?.rule.id == first.id)
    }

    @Test("Within a run, a later duplicate episode is suppressed; items run oldest first")
    func inRunDedupe() {
        let r = rule("show")
        let older = item("Show S01E01 720p", date: Sample.date(2024, 1, 1))
        let newer = item("Show S01E01 1080p", date: Sample.date(2024, 1, 2))
        let other = item("Show S01E02 720p", date: Sample.date(2024, 1, 3))
        let results = RuleMatcher.run(rules: [r], items: [other, newer, older], history: [])
        #expect(results.map(\.item.id) == [older.id, other.id])
    }

    @Test("Within a run, the same info hash is only added once")
    func inRunHashDedupe() {
        let a = rule("alpha") { $0.suppressDuplicateEpisodes = false }
        let b = rule("beta") { $0.suppressDuplicateEpisodes = false }
        let items = [item("alpha release", hash: Sample.v1, date: Sample.date(2024, 1, 1)),
                     item("beta release", hash: Sample.v1, date: Sample.date(2024, 1, 2))]
        let results = RuleMatcher.run(rules: [a, b], items: items, history: [])
        #expect(results.map(\.item.title) == ["alpha release"])
    }

    @Test("Disabled rules are skipped unless requested; invalid rules always are")
    func disabledAndInvalid() {
        let disabled = rule("show", enabled: false)
        let invalid = rule("", enabled: true)
        let items = [item("Show S01E01")]
        #expect(RuleMatcher.run(rules: [disabled], items: items, history: []).isEmpty)
        #expect(RuleMatcher.run(rules: [disabled], items: items, history: [], includeDisabled: true).count == 1)
        #expect(RuleMatcher.run(rules: [invalid], items: items, history: [], includeDisabled: true).isEmpty)
        #expect(!AutomationRule(name: "new").isEnabled)
    }

    @Test("History from earlier runs is respected")
    func history() {
        let r = rule("show")
        let key = "rule:\(r.id.uuidString)|ep:s01e01"
        #expect(RuleMatcher.run(rules: [r], items: [item("Show S01E01")], history: [key]).isEmpty)
    }

    // MARK: Validation

    @Test("Validation messages")
    func validation() {
        #expect(rule("ok").validationError == nil)
        #expect(rule { $0.mustContain = ["x"] }.validationError == nil)
        #expect(rule("   ").validationError == "Enter a title pattern or at least one required word.")
        #expect(rule(String(repeating: "a", count: 1_001)).validationError == "The pattern is too long.")
        #expect(rule(String(repeating: "a", count: 1_000)).validationError == nil)
        #expect(rule("([", kind: .regex).validationError == "The regular expression isn’t valid.")
        #expect(rule("([", kind: .plain).validationError == nil)
        #expect(rule("ok") { $0.episodeFilterText = "nonsense" }.validationError == "Episode ranges look like “1x01-1x10; 2x-”.")
        #expect(rule("ok") { $0.minimumSize = 10; $0.maximumSize = 5 }.validationError == "The minimum size is larger than the maximum size.")
        #expect(rule("ok") { $0.minimumSize = 5; $0.maximumSize = 5 }.validationError == nil)
        for kind in AutomationRule.MatchKind.allCases { #expect(!kind.title.isEmpty) }
    }

    @Test("Rules round-trip through Codable")
    func codable() throws {
        let original = rule("show", kind: .glob) {
            $0.feedIDs = [feedA]; $0.qualities = ["1080p"]; $0.minimumSize = 1; $0.labelIDs = [UUID()]
            $0.startMode = .paused; $0.episodeFilterText = "1x01-10"
        }
        #expect(try JSONDecoder().decode(AutomationRule.self, from: JSONEncoder().encode(original)) == original)
    }
}
