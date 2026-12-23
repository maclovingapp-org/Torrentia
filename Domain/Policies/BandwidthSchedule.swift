import Foundation

/// A weekly day-and-time bandwidth schedule.
///
/// Rules are evaluated in wall-clock time of `timeZoneIdentifier` (or the Mac's current
/// time zone). A rule whose end is earlier than its start wraps past midnight and belongs
/// to the day it starts on. Start is inclusive and end is exclusive. When rules overlap, the
/// most restrictive mode wins (paused > alternative > custom > normal).
public struct BandwidthSchedule: Sendable, Codable, Hashable {
    public var isEnabled: Bool
    public var rules: [ScheduleRule]
    public var timeZoneIdentifier: String?

    public init(isEnabled: Bool = false, rules: [ScheduleRule] = [], timeZoneIdentifier: String? = nil) {
        self.isEnabled = isEnabled; self.rules = rules; self.timeZoneIdentifier = timeZoneIdentifier
    }

    public var timeZone: TimeZone { timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current }

    public func activeMode(at date: Date) -> ScheduleMode? {
        guard isEnabled else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekdayNumber = comps.weekday, let hour = comps.hour, let minute = comps.minute,
              let today = Weekday(rawValue: weekdayNumber) else { return nil }
        let minuteOfDay = hour * 60 + minute
        let yesterday = today.previous

        var matches: [ScheduleMode] = []
        for rule in rules where rule.isEnabled {
            if rule.startMinute == rule.endMinute {
                // A zero-length rule means "all day".
                if rule.days.contains(today) { matches.append(rule.mode) }
            } else if rule.startMinute < rule.endMinute {
                if rule.days.contains(today), minuteOfDay >= rule.startMinute, minuteOfDay < rule.endMinute {
                    matches.append(rule.mode)
                }
            } else {
                // Wraps midnight: [start, 24:00) on the rule's day, [00:00, end) on the next day.
                if rule.days.contains(today), minuteOfDay >= rule.startMinute { matches.append(rule.mode) }
                if rule.days.contains(yesterday), minuteOfDay < rule.endMinute { matches.append(rule.mode) }
            }
        }
        return matches.max(by: { $0.restrictiveness < $1.restrictiveness })
    }

    /// The next minute boundary after `date` (used to schedule re-evaluation).
    public static func nextEvaluation(after date: Date) -> Date {
        let seconds = date.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (floor(seconds / 60) + 1) * 60)
    }
}

public struct ScheduleRule: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var isEnabled: Bool
    public var days: Set<Weekday>
    /// Minutes after local midnight, 0…1439.
    public var startMinute: Int
    public var endMinute: Int
    public var mode: ScheduleMode

    public init(id: UUID = UUID(), isEnabled: Bool = true, days: Set<Weekday>, startMinute: Int, endMinute: Int, mode: ScheduleMode) {
        self.id = id; self.isEnabled = isEnabled; self.days = days
        self.startMinute = min(1439, max(0, startMinute)); self.endMinute = min(1440, max(0, endMinute)) % 1440
        self.mode = mode
    }
}

public enum ScheduleMode: Sendable, Codable, Hashable {
    case normal
    case alternativeSpeeds
    case limited(downloadBytesPerSecond: Int, uploadBytesPerSecond: Int)
    case paused

    var restrictiveness: Int {
        switch self {
        case .normal: 0
        case .limited: 1
        case .alternativeSpeeds: 2
        case .paused: 3
        }
    }

    public var title: String {
        switch self {
        case .normal: String(localized: "Normal speeds")
        case .alternativeSpeeds: String(localized: "Alternative speeds")
        case .limited: String(localized: "Custom limits")
        case .paused: String(localized: "Pause all transfers")
        }
    }
}

/// Weekdays numbered like `Calendar` (1 = Sunday).
public enum Weekday: Int, Sendable, Codable, CaseIterable, Comparable, Identifiable {
    case sunday = 1, monday, tuesday, wednesday, thursday, friday, saturday
    public var id: Int { rawValue }

    public var previous: Weekday { Weekday(rawValue: rawValue == 1 ? 7 : rawValue - 1)! }
    public static let weekdays: Set<Weekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]
    public static let weekend: Set<Weekday> = [.saturday, .sunday]

    public func shortName(calendar: Calendar = .autoupdatingCurrent) -> String {
        calendar.shortWeekdaySymbols[rawValue - 1]
    }

    /// Days in the locale's order (Monday-first in most regions).
    public static func ordered(calendar: Calendar = .autoupdatingCurrent) -> [Weekday] {
        let first = calendar.firstWeekday
        return (0..<7).map { Weekday(rawValue: ((first - 1 + $0) % 7) + 1)! }
    }

    public static func < (a: Weekday, b: Weekday) -> Bool { a.rawValue < b.rawValue }
}
