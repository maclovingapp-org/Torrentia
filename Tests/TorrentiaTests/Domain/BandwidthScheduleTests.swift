import Foundation
import Testing
@testable import TorrentiaDomain

@Suite("Bandwidth schedule")
struct BandwidthScheduleTests {
    // 2024-01-01 is a Monday; the week runs Mon 1 … Sun 7.
    private func utc(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { Sample.date(2024, 1, day, hour, minute) }

    private func schedule(_ rules: ScheduleRule..., timeZone: String? = "UTC", enabled: Bool = true) -> BandwidthSchedule {
        BandwidthSchedule(isEnabled: enabled, rules: rules, timeZoneIdentifier: timeZone)
    }

    private func minutes(_ hour: Int, _ minute: Int = 0) -> Int { hour * 60 + minute }

    // MARK: Boundaries

    @Test("Start is inclusive and end is exclusive, to the minute")
    func boundaries() {
        let s = schedule(ScheduleRule(days: [.monday], startMinute: minutes(9), endMinute: minutes(17), mode: .alternativeSpeeds))
        #expect(s.activeMode(at: utc(1, 8, 59)) == nil)
        #expect(s.activeMode(at: utc(1, 9, 0)) == .alternativeSpeeds)
        #expect(s.activeMode(at: utc(1, 9, 0).addingTimeInterval(59)) == .alternativeSpeeds)
        #expect(s.activeMode(at: utc(1, 16, 59)) == .alternativeSpeeds)
        #expect(s.activeMode(at: utc(1, 16, 59).addingTimeInterval(59.9)) == .alternativeSpeeds)
        #expect(s.activeMode(at: utc(1, 17, 0)) == nil)
        #expect(s.activeMode(at: utc(2, 10)) == nil)          // Tuesday
    }

    @Test("A rule wrapping midnight belongs to the day it starts")
    func wrapsMidnight() {
        let s = schedule(ScheduleRule(days: [.friday], startMinute: minutes(22), endMinute: minutes(6), mode: .paused))
        #expect(s.activeMode(at: utc(5, 21, 59)) == nil)      // Fri before start
        #expect(s.activeMode(at: utc(5, 22, 0)) == .paused)   // Fri 22:00
        #expect(s.activeMode(at: utc(5, 23, 59)) == .paused)
        #expect(s.activeMode(at: utc(6, 0, 0)) == .paused)    // Sat 00:00 (carried over)
        #expect(s.activeMode(at: utc(6, 5, 59)) == .paused)
        #expect(s.activeMode(at: utc(6, 6, 0)) == nil)        // Sat 06:00 is the exclusive end
        #expect(s.activeMode(at: utc(6, 22, 30)) == nil)      // Saturday itself isn't in the rule
        #expect(s.activeMode(at: utc(4, 23, 0)) == nil)       // Thursday night
        #expect(s.activeMode(at: utc(5, 3, 0)) == nil)        // Fri early morning belongs to Thursday
    }

    @Test("Saturday night rules carry into Sunday morning")
    func saturdayToSunday() {
        let s = schedule(ScheduleRule(days: [.saturday], startMinute: minutes(23), endMinute: minutes(2), mode: .alternativeSpeeds))
        #expect(s.activeMode(at: utc(6, 23, 30)) == .alternativeSpeeds)
        #expect(s.activeMode(at: utc(7, 1, 59)) == .alternativeSpeeds)
        #expect(s.activeMode(at: utc(7, 2, 0)) == nil)
        #expect(s.activeMode(at: utc(7, 23, 30)) == nil)
    }

    @Test("Sunday night rules carry into Monday morning")
    func sundayToMonday() {
        let s = schedule(ScheduleRule(days: [.sunday], startMinute: minutes(23), endMinute: minutes(2), mode: .paused))
        #expect(s.activeMode(at: utc(7, 22, 59)) == nil)                      // Sunday before the start
        #expect(s.activeMode(at: utc(7, 23, 0)) == .paused)
        #expect(s.activeMode(at: Sample.date(2024, 1, 8, 1, 0)) == .paused)   // Monday 01:00
        #expect(s.activeMode(at: utc(1, 1, 0)) == .paused)                    // 2023-12-31 was a Sunday too
        #expect(s.activeMode(at: utc(1, 2, 0)) == nil)
        #expect(s.activeMode(at: utc(2, 1, 0)) == nil)                        // Tuesday
    }

    @Test("Equal start and end means all day")
    func allDay() {
        let s = schedule(ScheduleRule(days: [.wednesday], startMinute: 0, endMinute: 0, mode: .paused))
        #expect(s.activeMode(at: utc(3, 0, 0)) == .paused)
        #expect(s.activeMode(at: utc(3, 12, 0)) == .paused)
        #expect(s.activeMode(at: utc(3, 23, 59)) == .paused)
        #expect(s.activeMode(at: utc(4, 0, 0)) == nil)
        #expect(s.activeMode(at: utc(2, 23, 59)) == nil)

        let noon = schedule(ScheduleRule(days: [.wednesday], startMinute: minutes(12), endMinute: minutes(12), mode: .paused))
        #expect(noon.activeMode(at: utc(3, 0, 0)) == .paused)
    }

    @Test("Rule minutes are clamped; an end of 24:00 wraps to midnight")
    func ruleClamping() {
        let late = ScheduleRule(days: [.monday], startMinute: 2_000, endMinute: -5, mode: .normal)
        #expect(late.startMinute == 1_439)
        #expect(late.endMinute == 0)
        let full = ScheduleRule(days: [.monday], startMinute: 0, endMinute: 1_440, mode: .paused)
        #expect(full.endMinute == 0)
        // 00:00–24:00 is therefore all day.
        #expect(schedule(full).activeMode(at: utc(1, 23, 59)) == .paused)
        let evening = ScheduleRule(days: [.monday], startMinute: minutes(22), endMinute: 1_440, mode: .paused)
        #expect(schedule(evening).activeMode(at: utc(1, 23, 59)) == .paused)
        #expect(schedule(evening).activeMode(at: utc(2, 0, 0)) == nil)
    }

    // MARK: Enabling and overlap

    @Test("Disabled rules and disabled schedules are ignored")
    func disabled() {
        let rule = ScheduleRule(days: Set(Weekday.allCases), startMinute: 0, endMinute: 0, mode: .paused)
        var off = rule; off.isEnabled = false
        #expect(schedule(rule).activeMode(at: utc(1, 12)) == .paused)
        #expect(schedule(off).activeMode(at: utc(1, 12)) == nil)
        #expect(schedule(rule, enabled: false).activeMode(at: utc(1, 12)) == nil)
        #expect(BandwidthSchedule().activeMode(at: utc(1, 12)) == nil)
        #expect(schedule().activeMode(at: utc(1, 12)) == nil)
    }

    @Test("Overlapping rules: the most restrictive mode wins")
    func overlap() {
        let limited = ScheduleMode.limited(downloadBytesPerSecond: 1_000, uploadBytesPerSecond: 500)
        func rule(_ mode: ScheduleMode) -> ScheduleRule {
            ScheduleRule(days: [.monday], startMinute: minutes(8), endMinute: minutes(18), mode: mode)
        }
        let at = utc(1, 12)
        #expect(schedule(rule(.normal), rule(limited), rule(.alternativeSpeeds), rule(.paused)).activeMode(at: at) == .paused)
        #expect(schedule(rule(limited), rule(.alternativeSpeeds)).activeMode(at: at) == .alternativeSpeeds)
        #expect(schedule(rule(.normal), rule(limited)).activeMode(at: at) == limited)
        #expect(schedule(rule(.normal)).activeMode(at: at) == .normal)
        // A wrapping rule from yesterday and today's rule overlap too.
        let overnight = ScheduleRule(days: [.sunday], startMinute: minutes(20), endMinute: minutes(10), mode: .paused)
        #expect(schedule(rule(.normal), overnight).activeMode(at: utc(1, 9)) == .paused)
        #expect(schedule(rule(.normal), overnight).activeMode(at: utc(1, 10)) == .normal)
    }

    // MARK: Time zones

    @Test("Rules are evaluated in the schedule's own time zone")
    func explicitTimeZones() {
        let instant = utc(1, 12)   // 07:00 in New York, 21:00 in Tokyo, both Monday
        let morning = ScheduleRule(days: [.monday], startMinute: minutes(6), endMinute: minutes(8), mode: .paused)
        let evening = ScheduleRule(days: [.monday], startMinute: minutes(20), endMinute: minutes(22), mode: .alternativeSpeeds)
        #expect(schedule(morning, evening, timeZone: "America/New_York").activeMode(at: instant) == .paused)
        #expect(schedule(morning, evening, timeZone: "Asia/Tokyo").activeMode(at: instant) == .alternativeSpeeds)
        #expect(schedule(morning, evening, timeZone: "UTC").activeMode(at: instant) == nil)
    }

    @Test("The weekday comes from the schedule's time zone too")
    func weekdayAcrossZones() {
        // Monday 01:00 UTC is still Sunday evening in New York.
        let sundayEvening = ScheduleRule(days: [.sunday], startMinute: minutes(19), endMinute: minutes(21), mode: .paused)
        #expect(schedule(sundayEvening, timeZone: "America/New_York").activeMode(at: utc(1, 1)) == .paused)
        #expect(schedule(sundayEvening, timeZone: "UTC").activeMode(at: utc(1, 1)) == nil)
    }

    @Test("An unknown time zone falls back to the current one")
    func unknownTimeZone() {
        #expect(BandwidthSchedule(timeZoneIdentifier: "Not/AZone").timeZone == TimeZone.current)
        #expect(BandwidthSchedule(timeZoneIdentifier: nil).timeZone == TimeZone.current)
        #expect(BandwidthSchedule(timeZoneIdentifier: "Asia/Tokyo").timeZone.identifier == "Asia/Tokyo")
    }

    @Test("Spring-forward day: wall-clock rules follow the local clock")
    func springForward() {
        // 2024-03-10: New York clocks jump from 01:59:59 EST to 03:00 EDT (07:00 UTC).
        let tz = "America/New_York"
        let threeAM = ScheduleRule(days: [.sunday], startMinute: minutes(3), endMinute: minutes(4), mode: .paused)
        let span = ScheduleRule(days: [.sunday], startMinute: minutes(1), endMinute: minutes(4), mode: .alternativeSpeeds)
        #expect(schedule(threeAM, timeZone: tz).activeMode(at: Sample.date(2024, 3, 10, 6, 59)) == nil)   // 01:59 EST
        #expect(schedule(threeAM, timeZone: tz).activeMode(at: Sample.date(2024, 3, 10, 7, 0)) == .paused) // 03:00 EDT
        #expect(schedule(span, timeZone: tz).activeMode(at: Sample.date(2024, 3, 10, 6, 30)) == .alternativeSpeeds)
        #expect(schedule(span, timeZone: tz).activeMode(at: Sample.date(2024, 3, 10, 7, 30)) == .alternativeSpeeds)
        #expect(schedule(span, timeZone: tz).activeMode(at: Sample.date(2024, 3, 10, 8, 0)) == nil)        // 04:00 EDT
        // The non-existent 02:xx hour never matches.
        let missingHour = ScheduleRule(days: [.sunday], startMinute: minutes(2), endMinute: minutes(3), mode: .paused)
        for minute in stride(from: 0, to: 180, by: 5) {
            let instant = Sample.date(2024, 3, 10, 5, 0).addingTimeInterval(Double(minute) * 60)
            #expect(schedule(missingHour, timeZone: tz).activeMode(at: instant) == nil)
        }
    }

    @Test("Fall-back day: a repeated hour matches both times")
    func fallBack() {
        // 2024-11-03: 01:30 happens at 05:30 UTC (EDT) and again at 06:30 UTC (EST).
        let tz = "America/New_York"
        let rule = ScheduleRule(days: [.sunday], startMinute: minutes(1), endMinute: minutes(2), mode: .paused)
        #expect(schedule(rule, timeZone: tz).activeMode(at: Sample.date(2024, 11, 3, 5, 30)) == .paused)
        #expect(schedule(rule, timeZone: tz).activeMode(at: Sample.date(2024, 11, 3, 6, 30)) == .paused)
        #expect(schedule(rule, timeZone: tz).activeMode(at: Sample.date(2024, 11, 3, 7, 0)) == nil)   // 02:00 EST
    }

    // MARK: Helpers

    @Test("Next evaluation is the next whole minute", arguments: [0.0, 0.5, 59.999, 60, 125.5, -30])
    func nextEvaluation(offset: Double) {
        let date = Date(timeIntervalSinceReferenceDate: 1_000_000 * 60 + offset)
        let next = BandwidthSchedule.nextEvaluation(after: date)
        #expect(next > date)
        #expect(next.timeIntervalSince(date) <= 60)
        #expect(next.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60) == 0)
    }

    @Test("Next evaluation examples")
    func nextEvaluationExamples() {
        #expect(BandwidthSchedule.nextEvaluation(after: Date(timeIntervalSinceReferenceDate: 125.5)) == Date(timeIntervalSinceReferenceDate: 180))
        #expect(BandwidthSchedule.nextEvaluation(after: Date(timeIntervalSinceReferenceDate: 120)) == Date(timeIntervalSinceReferenceDate: 180))
    }

    @Test("Weekday previous wraps Sunday to Saturday")
    func previous() {
        #expect(Weekday.sunday.previous == .saturday)
        #expect(Weekday.monday.previous == .sunday)
        #expect(Weekday.saturday.previous == .friday)
        for day in Weekday.allCases { #expect(Weekday.allCases.contains(day.previous)) }
        #expect(Weekday.weekdays.count == 5 && Weekday.weekend == [.saturday, .sunday])
        #expect(Weekday.weekdays.isDisjoint(with: Weekday.weekend))
    }

    @Test("Ordered weekdays follow the calendar's first weekday")
    func ordered() {
        var mondayFirst = Calendar(identifier: .gregorian)
        mondayFirst.firstWeekday = 2
        #expect(Weekday.ordered(calendar: mondayFirst) == [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday])
        var sundayFirst = Calendar(identifier: .gregorian)
        sundayFirst.firstWeekday = 1
        #expect(Weekday.ordered(calendar: sundayFirst) == Weekday.allCases)
        var saturdayFirst = Calendar(identifier: .gregorian)
        saturdayFirst.firstWeekday = 7
        #expect(Weekday.ordered(calendar: saturdayFirst).first == .saturday)
        #expect(Weekday.ordered(calendar: saturdayFirst).last == .friday)
    }

    @Test("Short weekday names come from the calendar's locale")
    func shortNames() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        #expect(Weekday.monday.shortName(calendar: calendar) == "Mon")
        #expect(Weekday.sunday.shortName(calendar: calendar) == "Sun")
    }

    @Test("Schedules round-trip through Codable")
    func codable() throws {
        let original = schedule(
            ScheduleRule(days: [.monday, .friday], startMinute: 60, endMinute: 120,
                         mode: .limited(downloadBytesPerSecond: 10, uploadBytesPerSecond: 5)),
            ScheduleRule(isEnabled: false, days: [.sunday], startMinute: 0, endMinute: 0, mode: .paused),
            timeZone: "Europe/Berlin")
        let decoded = try JSONDecoder().decode(BandwidthSchedule.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
        for mode in [ScheduleMode.normal, .alternativeSpeeds, .paused, .limited(downloadBytesPerSecond: 1, uploadBytesPerSecond: 1)] {
            #expect(!mode.title.isEmpty)
        }
    }
}
