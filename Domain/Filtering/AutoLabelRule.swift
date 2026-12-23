import Foundation

/// A rule that labels new torrents by what's in them, like Transmission's group rules. The
/// label's remembered folder (if any) then becomes the torrent's destination.
public struct AutoLabelRule: Sendable, Codable, Hashable, Identifiable {
    public enum Field: String, Sendable, Codable, CaseIterable, Identifiable {
        case name, tracker, anyFile, fileExtension
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .name: String(localized: "Name")
            case .tracker: String(localized: "Tracker")
            case .anyFile: String(localized: "Any file name")
            case .fileExtension: String(localized: "Any file type")
            }
        }
    }

    public enum Match: String, Sendable, Codable, CaseIterable, Identifiable {
        case contains, beginsWith, endsWith, equals, regex
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .contains: String(localized: "contains")
            case .beginsWith: String(localized: "begins with")
            case .endsWith: String(localized: "ends with")
            case .equals: String(localized: "is")
            case .regex: String(localized: "matches pattern")
            }
        }
    }

    public var id: UUID
    public var isEnabled: Bool
    public var labelID: UUID
    public var field: Field
    public var match: Match
    public var value: String

    public init(id: UUID = UUID(), isEnabled: Bool = true, labelID: UUID, field: Field = .name, match: Match = .contains, value: String = "") {
        self.id = id; self.isEnabled = isEnabled; self.labelID = labelID
        self.field = field; self.match = match; self.value = value
    }

    /// What a rule can look at when a torrent is added.
    public struct Subject: Sendable {
        public var name: String
        /// Tracker hosts or URLs.
        public var trackers: [String]
        /// File paths; empty for a magnet link before its metadata arrives.
        public var files: [String]
        public init(name: String, trackers: [String], files: [String]) {
            self.name = name; self.trackers = trackers; self.files = files
        }
    }

    public func matches(_ subject: Subject) -> Bool {
        let needle = value.trimmingCharacters(in: .whitespaces)
        guard isEnabled, !needle.isEmpty else { return false }
        let candidates: [String]
        switch field {
        case .name: candidates = [subject.name]
        case .tracker: candidates = subject.trackers.map { URL(string: $0)?.host() ?? $0 }
        case .anyFile: candidates = subject.files.map { ($0 as NSString).lastPathComponent }
        case .fileExtension:
            let wanted = needle.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return subject.files.contains { ($0 as NSString).pathExtension.lowercased() == wanted }
        }
        return candidates.contains { test($0, needle) }
    }

    private func test(_ text: String, _ needle: String) -> Bool {
        switch match {
        case .contains: text.localizedCaseInsensitiveContains(needle)
        case .beginsWith: text.lowercased().hasPrefix(needle.lowercased())
        case .endsWith: text.lowercased().hasSuffix(needle.lowercased())
        case .equals: text.caseInsensitiveCompare(needle) == .orderedSame
        case .regex:
            // Bounded: patterns are the user's own, but a huge name list shouldn't stall adding.
            (try? NSRegularExpression(pattern: needle, options: [.caseInsensitive]))
                .map { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil } ?? false
        }
    }

    /// The first matching rule's label, in list order.
    public static func label(for subject: Subject, rules: [AutoLabelRule], knownLabels: Set<UUID>) -> UUID? {
        rules.first { knownLabels.contains($0.labelID) && $0.matches(subject) }?.labelID
    }
}
