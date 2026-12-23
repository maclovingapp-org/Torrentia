import Foundation

/// When the blocklist is next due for a download.
public enum BlocklistSchedule {
    public static func isDue(lastUpdated: Date?, everyDays: Int, now: Date) -> Bool {
        guard everyDays > 0 else { return false }
        guard let lastUpdated else { return true }
        return now.timeIntervalSince(lastUpdated) >= Double(everyDays) * 86_400
    }

    /// Seconds to wait before checking again: until it's due, but at least a minute and at
    /// most six hours, so a Mac that slept through the due time catches up soon after waking.
    public static func secondsUntilDue(lastUpdated: Date?, everyDays: Int, now: Date) -> Double {
        guard let lastUpdated, everyDays > 0 else { return 60 }
        let due = lastUpdated.addingTimeInterval(Double(everyDays) * 86_400)
        return min(max(due.timeIntervalSince(now), 60), 6 * 3600)
    }
}

/// Wording for the notification sent when the bandwidth schedule changes what's in force.
public enum ScheduleChangeText {
    public static func describe(from old: ScheduleMode?, to new: ScheduleMode?) -> (title: String, body: String)? {
        func name(_ m: ScheduleMode?) -> String {
            switch m {
            case .alternativeSpeeds?: String(localized: "Alternative speeds")
            case .limited?: String(localized: "Scheduled limits")
            case .paused?: String(localized: "Transfers paused")
            case .normal?, nil: String(localized: "Normal speeds")
            }
        }
        let a = name(old), b = name(new)
        guard a != b else { return nil }
        return (String(localized: "Schedule: \(b)"), String(localized: "Your bandwidth schedule switched from \(a.lowercased()) to \(b.lowercased())."))
    }
}

/// Bytes moved between two readings of the engine's session counters.
public enum StatisticsMath {
    /// Bytes moved since the previous reading. The engine's session counters only grow; if
    /// they go back (the engine restarted), the new reading counts from zero.
    public static func delta(previous: (down: Int64, up: Int64)?, current: (Int64, Int64)) -> (down: Int64, up: Int64) {
        guard let previous else { return (0, 0) }
        let d = current.0 >= previous.down ? current.0 - previous.down : current.0
        let u = current.1 >= previous.up ? current.1 - previous.up : current.1
        return (max(0, d), max(0, u))
    }
}
