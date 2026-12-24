import Foundation

/// A calendar date with no time or time zone, stored as days since 1970-01-01.
/// Ledger dates are plain dates, so arithmetic on them must never touch a time zone.
public struct Day: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let number: Int

    public init(number: Int) { self.number = number }

    public init(_ year: Int, _ month: Int, _ day: Int) {
        // Days-from-civil (Howard Hinnant), proleptic Gregorian.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        number = era * 146_097 + doe - 719_468
    }

    /// Parses `YYYY-MM-DD`. Returns nil for dates that do not exist, such as 2024-02-30.
    public init?(iso: String) {
        let parts = iso.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        self.init(validYear: y, month: m, day: d)
    }

    public init?(validYear y: Int, month m: Int, day d: Int) {
        guard (1...9999).contains(y), (1...12).contains(m), d >= 1, d <= Day.daysIn(month: m, year: y) else { return nil }
        self.init(y, m, d)
    }

    public init(_ date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    public static var today: Day { Day(Date()) }

    public var components: (year: Int, month: Int, day: Int) {
        let z = number + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, doy - (153 * mp + 2) / 5 + 1)
    }

    public var year: Int { components.year }
    public var month: Int { components.month }
    public var dayOfMonth: Int { components.day }

    /// Local noon on this day, for charts, pickers and date formatters.
    public var date: Date {
        let c = components
        return Calendar.current.date(from: DateComponents(year: c.year, month: c.month, day: c.day, hour: 12)) ?? Date()
    }

    public var description: String {
        let c = components
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    public static func < (a: Day, b: Day) -> Bool { a.number < b.number }
    public static func + (a: Day, days: Int) -> Day { Day(number: a.number + days) }
    public static func - (a: Day, days: Int) -> Day { Day(number: a.number - days) }
    public static func - (a: Day, b: Day) -> Int { a.number - b.number }

    public static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Moves by whole months, clamping to the last day of a shorter month.
    public func adding(months: Int) -> Day {
        let c = components
        let index = c.year * 12 + (c.month - 1) + months
        let y = Int((Double(index) / 12).rounded(.down))
        let m = index - y * 12 + 1
        return Day(y, m, min(c.day, Day.daysIn(month: m, year: y)))
    }

    public func adding(years: Int) -> Day { adding(months: years * 12) }

    public var startOfMonth: Day { let c = components; return Day(c.year, c.month, 1) }
    public var endOfMonth: Day { let c = components; return Day(c.year, c.month, Day.daysIn(month: c.month, year: c.year)) }
    public var startOfYear: Day { Day(year, 1, 1) }
    /// Monday of this week. 1970-01-01 was a Thursday.
    public var startOfWeek: Day { self - (((number + 3) % 7) + 7) % 7 }

    /// Every day from `start` through `end`; empty when `end` is earlier.
    public static func days(from start: Day, through end: Day) -> [Day] {
        end < start ? [] : (start.number...end.number).map(Day.init(number:))
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let day = Day(iso: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid date \(text)"))
        }
        self = day
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

public struct DaySpan: Hashable, Sendable {
    public var start: Day
    public var end: Day

    public init(_ start: Day, _ end: Day) {
        self.start = start
        self.end = end
    }

    public static func month(of day: Day) -> DaySpan { DaySpan(day.startOfMonth, day.endOfMonth) }

    public func contains(_ day: Day) -> Bool { start <= day && day <= end }
    public var count: Int { end - start + 1 }
}

/// The preset ranges offered above every chart.
public enum Period: String, CaseIterable, Identifiable, Sendable {
    case lastDay, currentWeek, last7Days, currentMonth, last30Days, last90Days, currentYear, last365Days, last5Years

    public var id: String { rawValue }

    public func span(today: Day = .today) -> DaySpan {
        switch self {
        case .lastDay: return DaySpan(today - 1, today)
        case .currentWeek: return DaySpan(today.startOfWeek, today)
        case .last7Days: return DaySpan(today - 7, today)
        case .currentMonth: return DaySpan(today.startOfMonth, today)
        case .last30Days: return DaySpan(today - 30, today)
        case .last90Days: return DaySpan(today - 90, today)
        case .currentYear: return DaySpan(today.startOfYear, today)
        case .last365Days: return DaySpan(today - 365, today)
        case .last5Years: return DaySpan(today.adding(years: -5), today)
        }
    }

    public var shortLabel: String {
        switch self {
        case .lastDay: return "1D"
        case .currentWeek: return "WTD"
        case .last7Days: return "7D"
        case .currentMonth: return "MTD"
        case .last30Days: return "30D"
        case .last90Days: return "90D"
        case .currentYear: return "YTD"
        case .last365Days: return "365D"
        case .last5Years: return "5Y"
        }
    }

    public var label: String {
        switch self {
        case .lastDay: return "Last Day"
        case .currentWeek: return "Current Week"
        case .last7Days: return "Last 7 Days"
        case .currentMonth: return "Current Month"
        case .last30Days: return "Last 30 Days"
        case .last90Days: return "Last 90 Days"
        case .currentYear: return "Current Year"
        case .last365Days: return "Last 365 Days"
        case .last5Years: return "Last 5 Years"
        }
    }

    public var comparisonLabel: String {
        switch self {
        case .lastDay: return "vs. yesterday"
        case .currentWeek: return "vs. start of week"
        case .last7Days: return "vs. last week"
        case .currentMonth: return "vs. start of month"
        case .last30Days: return "vs. last month"
        case .last90Days: return "vs. last quarter"
        case .currentYear: return "vs. start of year"
        case .last365Days: return "vs. 1 year ago"
        case .last5Years: return "vs. 5 years ago"
        }
    }
}
