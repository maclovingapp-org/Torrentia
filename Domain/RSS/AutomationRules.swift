import Foundation

/// Season/episode information parsed from a release title.
public struct EpisodeInfo: Sendable, Hashable {
    public var season: Int?
    public var episodes: [Int]
    public var airDate: String?     // yyyy-mm-dd for date-based shows
    public var isSeasonPack: Bool { season != nil && episodes.isEmpty && airDate == nil }

    /// Key for duplicate suppression, e.g. "s01e05" or "2024-05-01".
    public var key: String? {
        if let airDate { return airDate }
        guard let season else { return nil }
        if episodes.isEmpty { return String(format: "s%02d", season) }
        return episodes.map { String(format: "s%02de%02d", season, $0) }.joined(separator: "+")
    }
}

public enum EpisodeParser {
    private static let patterns: [NSRegularExpression] = [
        // S01E02, S01E02E03, S01E02-E05, s1e2
        try! NSRegularExpression(pattern: #"(?i)\bS(\d{1,3})[ ._-]?E(\d{1,4})(?:(?:-?E|-)(\d{1,4}))?"#),
        // 1x02, 1x02-03
        try! NSRegularExpression(pattern: #"(?i)\b(\d{1,2})x(\d{2,3})(?:-(\d{2,3}))?\b"#),
        // Season 1 Episode 2
        try! NSRegularExpression(pattern: #"(?i)\bSeason[ ._-]?(\d{1,3})[ ._-]+Episode[ ._-]?(\d{1,4})"#),
    ]
    private static let seasonPack = try! NSRegularExpression(pattern: #"(?i)\b(?:S(\d{1,3})|Season[ ._-]?(\d{1,3}))\b(?![ ._-]?E\d)"#)
    private static let datePattern = try! NSRegularExpression(pattern: #"\b(19\d{2}|20\d{2})[ ._-](0[1-9]|1[0-2])[ ._-](0[1-9]|[12]\d|3[01])\b"#)

    public static func parse(_ title: String) -> EpisodeInfo? {
        let ns = title as NSString
        let full = NSRange(location: 0, length: ns.length)
        for regex in patterns {
            guard let m = regex.firstMatch(in: title, range: full) else { continue }
            func int(_ i: Int) -> Int? {
                // Not every pattern has a third (range-end) group; range(at:) traps past the last group.
                guard i < m.numberOfRanges else { return nil }
                let r = m.range(at: i)
                return r.location == NSNotFound ? nil : Int(ns.substring(with: r))
            }
            guard let season = int(1), let first = int(2) else { continue }
            var episodes = [first]
            if let last = int(3), last > first, last - first < 100 { episodes = Array(first...last) }
            return EpisodeInfo(season: season, episodes: episodes, airDate: nil)
        }
        if let m = datePattern.firstMatch(in: title, range: full) {
            let date = [1, 2, 3].map { ns.substring(with: m.range(at: $0)) }.joined(separator: "-")
            return EpisodeInfo(season: nil, episodes: [], airDate: date)
        }
        if let m = seasonPack.firstMatch(in: title, range: full) {
            let r1 = m.range(at: 1), r2 = m.range(at: 2)
            let text = r1.location != NSNotFound ? ns.substring(with: r1) : ns.substring(with: r2)
            if let season = Int(text) { return EpisodeInfo(season: season, episodes: [], airDate: nil) }
        }
        return nil
    }
}

/// Episode ranges, written like "1x01-1x10; 2x05; 3; 4x-". Empty matches everything.
///
/// * `3`        — any release from season 3 (including season packs)
/// * `2x05`     — exactly S02E05
/// * `1x01-1x10` or `1x01-10` — S01E01 through S01E10
/// * `4x-` / `4x` — season 4 onwards; `4x06-` — S04E06 onwards, including later seasons
public struct EpisodeFilter: Sendable, Hashable {
    public enum Segment: Sendable, Hashable {
        case season(Int)
        case from(season: Int, episode: Int)
        case range(season: Int, first: Int, last: Int)
    }

    public var segments: [Segment]

    public init?(_ text: String) {
        var segments: [Segment] = []
        for raw in text.split(separator: ";") {
            let part = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if part.isEmpty { continue }
            let pieces = part.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            // point = (season, episode?, hadX)
            func point(_ s: String) -> (Int, Int?, Bool)? {
                let comps = s.split(separator: "x", omittingEmptySubsequences: false).map(String.init)
                if comps.count == 1, let season = Int(comps[0]), season >= 0 { return (season, nil, false) }
                if comps.count == 2, let season = Int(comps[0]), season >= 0 {
                    if comps[1].isEmpty { return (season, nil, true) }
                    if let ep = Int(comps[1]), ep >= 0 { return (season, ep, true) }
                }
                return nil
            }
            guard let start = point(pieces[0]) else { return nil }
            if pieces.count == 1 {
                switch (start.1, start.2) {
                case (nil, false): segments.append(.season(start.0))
                case (nil, true): segments.append(.from(season: start.0, episode: 1))
                case (let ep?, _): segments.append(.range(season: start.0, first: ep, last: ep))
                }
                continue
            }
            let tail = pieces[1]
            if tail.isEmpty {
                segments.append(.from(season: start.0, episode: start.1 ?? 1))
            } else if let last = Int(tail), let first = start.1, last >= first {
                segments.append(.range(season: start.0, first: first, last: last))
            } else if let end = point(tail), end.0 == start.0, let first = start.1, let last = end.1, last >= first {
                segments.append(.range(season: start.0, first: first, last: last))
            } else {
                return nil
            }
        }
        self.segments = segments
    }

    public func matches(_ info: EpisodeInfo?) -> Bool {
        guard !segments.isEmpty else { return true }
        guard let info, let season = info.season else { return false }
        return segments.contains { segment in
            switch segment {
            case .season(let s):
                return season == s
            case .from(let s, let e):
                if season > s { return true }
                guard season == s else { return false }
                return info.episodes.isEmpty ? e <= 1 : info.episodes.allSatisfy { $0 >= e }
            case .range(let s, let first, let last):
                return season == s && !info.episodes.isEmpty && info.episodes.allSatisfy { (first...last).contains($0) }
            }
        }
    }
}

public struct AutomationRule: Sendable, Codable, Hashable, Identifiable {
    public enum MatchKind: String, Sendable, Codable, CaseIterable, Identifiable {
        case plain, glob, regex
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .plain: String(localized: "Contains text")
            case .glob: String(localized: "Wildcard (* and ?)")
            case .regex: String(localized: "Regular expression")
            }
        }
    }

    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    /// Feeds this rule watches; empty means every feed.
    public var feedIDs: Set<UUID>
    public var matchKind: MatchKind
    public var pattern: String
    public var caseSensitive: Bool
    public var mustContain: [String]
    public var mustNotContain: [String]
    public var episodeFilterText: String
    public var qualities: [String]          // e.g. ["1080p", "720p"]; empty = any
    public var minimumSize: Int64?
    public var maximumSize: Int64?
    public var suppressDuplicateEpisodes: Bool
    /// Only items published within this many days; nil means any age.
    public var maximumAgeDays: Int?

    // Actions
    public var destinationBookmarkKey: String?
    public var labelIDs: [UUID]
    public var groupID: UUID?
    public var startMode: AddTorrentOptions.StartMode
    public var lastMatched: Date?

    public init(id: UUID = UUID(), name: String, isEnabled: Bool = false, feedIDs: Set<UUID> = [], matchKind: MatchKind = .plain,
                pattern: String = "", caseSensitive: Bool = false, mustContain: [String] = [], mustNotContain: [String] = [],
                episodeFilterText: String = "", qualities: [String] = [], minimumSize: Int64? = nil, maximumSize: Int64? = nil,
                suppressDuplicateEpisodes: Bool = true, maximumAgeDays: Int? = nil, destinationBookmarkKey: String? = nil, labelIDs: [UUID] = [],
                groupID: UUID? = nil, startMode: AddTorrentOptions.StartMode = .start, lastMatched: Date? = nil) {
        self.id = id; self.name = name; self.isEnabled = isEnabled; self.feedIDs = feedIDs; self.matchKind = matchKind
        self.pattern = pattern; self.caseSensitive = caseSensitive; self.mustContain = mustContain
        self.mustNotContain = mustNotContain; self.episodeFilterText = episodeFilterText; self.qualities = qualities
        self.minimumSize = minimumSize; self.maximumSize = maximumSize
        self.suppressDuplicateEpisodes = suppressDuplicateEpisodes; self.maximumAgeDays = maximumAgeDays
        self.destinationBookmarkKey = destinationBookmarkKey
        self.labelIDs = labelIDs; self.groupID = groupID; self.startMode = startMode; self.lastMatched = lastMatched
    }

    public static let knownQualities = ["2160p", "1080p", "720p", "576p", "480p"]

    /// Returns a description of what's wrong with the rule, or nil if it's usable.
    public var validationError: String? {
        if pattern.trimmingCharacters(in: .whitespaces).isEmpty && mustContain.isEmpty {
            return String(localized: "Enter a title pattern or at least one required word.")
        }
        if pattern.count > 1_000 { return String(localized: "The pattern is too long.") }
        if matchKind == .regex, (try? NSRegularExpression(pattern: pattern)) == nil {
            return String(localized: "The regular expression isn’t valid.")
        }
        if !episodeFilterText.isEmpty, EpisodeFilter(episodeFilterText) == nil {
            return String(localized: "Episode ranges look like “1x01-1x10; 2x-”.")
        }
        if let minimumSize, let maximumSize, minimumSize > maximumSize {
            return String(localized: "The minimum size is larger than the maximum size.")
        }
        return nil
    }
}

public struct RuleEvaluation: Sendable, Hashable {
    public var matched: Bool
    /// Why the item did or didn't match, in order, for the dry-run preview.
    public var reasons: [String]
    /// Key recorded in the download history to suppress duplicates.
    public var duplicateKey: String
    public var isDuplicate: Bool
}

public enum RuleMatcher {
    /// Evaluates one item against one rule. `history` contains duplicate keys already downloaded
    /// for this rule (and globally-seen info hashes).
    public static func evaluate(_ rule: AutomationRule, item: FeedItem, history: Set<String>, now: Date = Date()) -> RuleEvaluation {
        var reasons: [String] = []
        let episode = EpisodeParser.parse(item.title)
        let dupKey = duplicateKey(rule: rule, item: item, episode: episode)
        func fail(_ why: String) -> RuleEvaluation {
            RuleEvaluation(matched: false, reasons: reasons + [why], duplicateKey: dupKey, isDuplicate: false)
        }

        if !rule.feedIDs.isEmpty && !rule.feedIDs.contains(item.feedID) { return fail(String(localized: "From a feed this rule doesn’t watch")) }
        if item.downloadTarget == nil { return fail(String(localized: "No torrent or magnet link in the item")) }

        let options: String.CompareOptions = rule.caseSensitive ? [] : [.caseInsensitive, .diacriticInsensitive]
        let title = item.title
        let pattern = rule.pattern.trimmingCharacters(in: .whitespaces)
        if !pattern.isEmpty {
            let matched: Bool
            switch rule.matchKind {
            case .plain: matched = title.range(of: pattern, options: options) != nil
            case .glob: matched = globMatches(pattern, title, caseSensitive: rule.caseSensitive)
            case .regex:
                guard let regex = try? NSRegularExpression(pattern: pattern, options: rule.caseSensitive ? [] : [.caseInsensitive]) else {
                    return fail(String(localized: "Invalid regular expression"))
                }
                matched = regex.firstMatch(in: title, range: NSRange(location: 0, length: (title as NSString).length)) != nil
            }
            guard matched else { return fail(String(localized: "Title doesn’t match the pattern")) }
            reasons.append(String(localized: "Title matches the pattern"))
        }
        for word in rule.mustContain where !word.isEmpty {
            guard title.range(of: word, options: options) != nil else { return fail(String(localized: "Missing required word “\(word)”")) }
        }
        for word in rule.mustNotContain where !word.isEmpty {
            if title.range(of: word, options: options) != nil { return fail(String(localized: "Contains excluded word “\(word)”")) }
        }
        if !rule.qualities.isEmpty {
            guard rule.qualities.contains(where: { title.range(of: $0, options: .caseInsensitive) != nil }) else {
                return fail(String(localized: "Quality isn’t one of \(rule.qualities.joined(separator: ", "))"))
            }
        }
        if let filter = EpisodeFilter(rule.episodeFilterText), !filter.segments.isEmpty {
            guard filter.matches(episode) else { return fail(String(localized: "Episode is outside \(rule.episodeFilterText)")) }
            reasons.append(String(localized: "Episode is in range"))
        }
        if let size = item.size {
            if let min = rule.minimumSize, size < min { return fail(String(localized: "Smaller than the minimum size")) }
            if let max = rule.maximumSize, size > max { return fail(String(localized: "Larger than the maximum size")) }
        } else if rule.minimumSize != nil || rule.maximumSize != nil {
            reasons.append(String(localized: "Size unknown; size limits not applied"))
        }
        if let days = rule.maximumAgeDays, days > 0 {
            if let published = item.publishedDate {
                if now.timeIntervalSince(published) > Double(days) * 86_400 {
                    return fail(String(localized: "Published more than \(days) days ago"))
                }
            } else {
                reasons.append(String(localized: "Publish date unknown; age limit not applied"))
            }
        }
        let duplicate = history.contains(dupKey) || (item.infoHash.map { history.contains("hash:" + $0) } ?? false)
        if duplicate {
            return RuleEvaluation(matched: false, reasons: reasons + [String(localized: "Already downloaded (duplicate)")],
                                  duplicateKey: dupKey, isDuplicate: true)
        }
        reasons.append(String(localized: "Will download"))
        return RuleEvaluation(matched: true, reasons: reasons, duplicateKey: dupKey, isDuplicate: false)
    }

    static func duplicateKey(rule: AutomationRule, item: FeedItem, episode: EpisodeInfo?) -> String {
        if rule.suppressDuplicateEpisodes, let key = episode?.key { return "rule:\(rule.id.uuidString)|ep:\(key)" }
        if let hash = item.infoHash { return "hash:" + hash }
        return "item:" + item.id
    }

    /// First-matching-rule-wins over an ordered rule list. Within one run, an item matched by
    /// one rule isn't matched again, and duplicate keys produced earlier in the run count.
    public static func run(rules: [AutomationRule], items: [FeedItem], history: Set<String>,
                           includeDisabled: Bool = false) -> [(rule: AutomationRule, item: FeedItem, evaluation: RuleEvaluation)] {
        var seen = history
        var results: [(AutomationRule, FeedItem, RuleEvaluation)] = []
        for item in items.sorted(by: { ($0.publishedDate ?? .distantPast) < ($1.publishedDate ?? .distantPast) }) {
            for rule in rules where (rule.isEnabled || includeDisabled) && rule.validationError == nil {
                let evaluation = evaluate(rule, item: item, history: seen)
                if evaluation.matched {
                    seen.insert(evaluation.duplicateKey)
                    if let h = item.infoHash { seen.insert("hash:" + h) }
                    results.append((rule, item, evaluation))
                    break
                }
            }
        }
        return results
    }

    static func globMatches(_ glob: String, _ text: String, caseSensitive: Bool) -> Bool {
        var regex = "^"
        for ch in glob {
            switch ch {
            case "*": regex += ".*"
            case "?": regex += "."
            default: regex += NSRegularExpression.escapedPattern(for: String(ch))
            }
        }
        regex += "$"
        guard let r = try? NSRegularExpression(pattern: regex, options: caseSensitive ? [.dotMatchesLineSeparators] : [.caseInsensitive, .dotMatchesLineSeparators]) else { return false }
        return r.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}
