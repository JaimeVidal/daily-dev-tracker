import Foundation

public enum DateFormatting {
    /// Parses an ISO-8601 timestamp string (with or without fractional seconds) into a `Date`.
    public static func parseISO8601(_ string: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: string) {
            return d
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }

    /// Formats a `Date` as local `"YYYY-MM-DD"`.
    public static func localDayKey(from date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Returns ordered list of local `"YYYY-MM-DD"` day keys for the last `days` calendar days ending on `now`.
    public static func dayKeys(for days: Int, endingAt now: Date = Date(), calendar: Calendar = .current) -> [String] {
        let startOfToday = calendar.startOfDay(for: now)
        return (0..<days).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: startOfToday) else { return nil }
            return localDayKey(from: date, calendar: calendar)
        }
    }

    /// Returns a `Date` representing `days` days ago (at start of day in local calendar).
    public static func cutoffDate(days: Int, endingAt now: Date = Date(), calendar: Calendar = .current) -> Date {
        let startOfToday = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -(days - 1), to: startOfToday) ?? startOfToday
    }

    /// Parses `"YYYY-MM-DD"` back into a local `Date` (noon to avoid DST edge issues).
    public static func date(fromDayKey key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]) else { return nil }
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = 12
        return calendar.date(from: comps)
    }

    /// Returns the Monday-start `"YYYY-MM-DD"` week bucket key containing `dayKey`.
    public static func weekBucketKey(for dayKey: String, calendar: Calendar = .current) -> String {
        guard let date = date(fromDayKey: dayKey, calendar: calendar) else { return dayKey }
        let weekday = calendar.component(.weekday, from: date) // 1 = Sun, 2 = Mon, ...
        let daysFromMonday = (weekday + 5) % 7
        guard let monday = calendar.date(byAdding: .day, value: -daysFromMonday, to: date) else { return dayKey }
        return localDayKey(from: monday, calendar: calendar)
    }

    /// Returns `"YYYY-MM"` month bucket key for `dayKey`.
    public static func monthBucketKey(for dayKey: String) -> String {
        String(dayKey.prefix(7))
    }

    /// Returns all contiguous `"YYYY-MM-DD"` day keys from `startDayKey` through `endDayKey` inclusive.
    public static func allDayKeys(from startDayKey: String, to endDayKey: String, calendar: Calendar = .current) -> [String] {
        guard let startDate = date(fromDayKey: startDayKey, calendar: calendar),
              let endDate = date(fromDayKey: endDayKey, calendar: calendar),
              startDate <= endDate else {
            return [endDayKey]
        }
        var keys: [String] = []
        var cursor = calendar.startOfDay(for: startDate)
        let end = calendar.startOfDay(for: endDate)
        while cursor <= end {
            keys.append(localDayKey(from: cursor, calendar: calendar))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return keys
    }
}
