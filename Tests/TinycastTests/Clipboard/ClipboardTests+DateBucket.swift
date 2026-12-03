import Foundation
import Testing

@testable import Tinycast

extension ClipboardTests {
    /// `DateBucket(for:)`'s queries, with `now` for today: `isDateInToday` reads the clock itself.
    private static func calendarQueryBucket(for date: Date, now: Date, calendar: Calendar) -> DateBucket {
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        if let dayBefore = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: dayBefore)
        {
            return .yesterday
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return .thisWeek }
        if calendar.isDate(date, equalTo: now, toGranularity: .month) { return .thisMonth }
        return .earlier
    }

    private static func calendar(_ locale: String, _ zone: String, firstWeekday: Int? = nil) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: locale)
        calendar.timeZone = TimeZone(identifier: zone)!
        if let firstWeekday { calendar.firstWeekday = firstWeekday }
        return calendar
    }

    /// Sunday- and Monday-first weeks; a DST change, a midnight DST skip and Apia's skipped day.
    @Test(arguments: [
        ("en_US", "America/New_York", nil, "2024-03-11T09:30:00Z"),
        ("en_US", "America/New_York", nil, "2024-11-03T16:00:00Z"),
        ("en_GB", "Europe/London", 2, "2024-04-01T00:30:00Z"),
        ("de_DE", "Europe/Berlin", nil, "2024-12-31T22:59:59Z"),
        ("pt_BR", "America/Sao_Paulo", nil, "2018-11-05T12:00:00Z"),
        ("en_WS", "Pacific/Apia", nil, "2011-12-30T12:00:00Z"),
        ("ja_JP", "Asia/Tokyo", nil, "2025-01-01T00:00:00Z")
    ] as [(String, String, Int?, String)])
    func dateBucketBoundariesMatchPerDateCalendarQueries(
        _ locale: String, _ zone: String, _ firstWeekday: Int?, _ nowText: String
    ) throws {
        let calendar = Self.calendar(locale, zone, firstWeekday: firstWeekday)
        let now = try #require(ISO8601DateFormatter().date(from: nowText))
        let boundaries = DateBucket.Boundaries(now: now, calendar: calendar)
        // Every 47 minutes from 45 days back to 10 ahead, plus each nearby midnight and its last second.
        var dates = stride(from: -45 * 86_400.0, through: 10 * 86_400.0, by: 47 * 60).map {
            now.addingTimeInterval($0)
        }
        for offset in -45...10 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let midnight = calendar.startOfDay(for: day)
            dates += [midnight, midnight.addingTimeInterval(-1)]
        }
        for date in dates {
            let expected = Self.calendarQueryBucket(for: date, now: now, calendar: calendar)
            #expect(boundaries.bucket(for: date) == expected, "\(date) around \(now) in \(zone)")
        }
    }

    @Test func dateBucketKeepsYesterdayAcrossAWeekStart() throws {
        let calendar = Self.calendar("en_GB", "Europe/London", firstWeekday: 2)
        // A Monday morning: yesterday is Sunday, the previous week, and still reads Yesterday.
        let now = try #require(ISO8601DateFormatter().date(from: "2024-04-08T09:00:00Z"))
        let sunday = now.addingTimeInterval(-86_400)
        let saturday = now.addingTimeInterval(-2 * 86_400)
        let boundaries = DateBucket.Boundaries(now: now, calendar: calendar)
        #expect(boundaries.bucket(for: now) == .today)
        #expect(boundaries.bucket(for: sunday) == .yesterday)
        #expect(boundaries.bucket(for: saturday) == .thisMonth)
        #expect(boundaries.bucket(for: now.addingTimeInterval(-40 * 86_400)) == .earlier)
    }
}
