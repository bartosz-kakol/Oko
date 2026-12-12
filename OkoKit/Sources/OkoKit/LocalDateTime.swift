import Foundation

/// Local wall-clock dates and times without a UTC offset, as used in tool arguments
/// (`YYYY-MM-DDTHH:mm` or `YYYY-MM-DD`), interpreted in the device's current time zone.
public enum LocalDateTime: Sendable, Equatable {
    case date(year: Int, month: Int, day: Int)
    case dateTime(year: Int, month: Int, day: Int, hour: Int, minute: Int)

    public var isDateOnly: Bool {
        if case .date = self { return true }
        return false
    }

    /// Parses `YYYY-MM-DD` or `YYYY-MM-DDTHH:mm` and validates the calendar values.
    public static func parse(_ string: String) -> LocalDateTime? {
        let text = string.trimmingCharacters(in: .whitespaces)
        if let match = text.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})/) {
            let value = LocalDateTime.date(year: Int(match.1)!, month: Int(match.2)!, day: Int(match.3)!)
            return value.isValid ? value : nil
        }
        if let match = text.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::\d{2})?/) {
            let value = LocalDateTime.dateTime(
                year: Int(match.1)!, month: Int(match.2)!, day: Int(match.3)!,
                hour: Int(match.4)!, minute: Int(match.5)!
            )
            return value.isValid ? value : nil
        }
        return nil
    }

    /// Parses `HH:mm` into hour and minute.
    public static func parseTime(_ string: String) -> (hour: Int, minute: Int)? {
        guard let match = string.trimmingCharacters(in: .whitespaces).wholeMatch(of: /(\d{1,2}):(\d{2})/),
              let hour = Int(match.1), let minute = Int(match.2),
              (0...23).contains(hour), (0...59).contains(minute)
        else { return nil }
        return (hour, minute)
    }

    public var dateComponents: DateComponents {
        switch self {
        case .date(let year, let month, let day):
            DateComponents(year: year, month: month, day: day)
        case .dateTime(let year, let month, let day, let hour, let minute):
            DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        }
    }

    /// The absolute date in the given calendar's time zone (midnight for date-only values).
    public func date(in calendar: Calendar = .current) -> Date? {
        var components = dateComponents
        components.hour = components.hour ?? 0
        components.minute = components.minute ?? 0
        components.second = 0
        return calendar.date(from: components)
    }

    private var isValid: Bool {
        let components = dateComponents
        guard let month = components.month, (1...12).contains(month),
              let day = components.day, (1...31).contains(day)
        else { return false }
        if let hour = components.hour, !(0...23).contains(hour) { return false }
        if let minute = components.minute, !(0...59).contains(minute) { return false }
        // Reject impossible dates such as 2026-02-30.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let date = calendar.date(from: DateComponents(year: components.year, month: month, day: day, hour: 12)) else { return false }
        return calendar.component(.day, from: date) == day && calendar.component(.month, from: date) == month
    }

    // MARK: Formatting

    private static func posixFormatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    /// `yyyy-MM-dd'T'HH:mm` in the given time zone.
    public static func string(from date: Date, timeZone: TimeZone = .current) -> String {
        posixFormatter("yyyy-MM-dd'T'HH:mm", timeZone: timeZone).string(from: date)
    }

    /// `yyyy-MM-dd` in the given time zone.
    public static func dateString(from date: Date, timeZone: TimeZone = .current) -> String {
        posixFormatter("yyyy-MM-dd", timeZone: timeZone).string(from: date)
    }

    /// `HH:mm` in the given time zone.
    public static func timeString(from date: Date, timeZone: TimeZone = .current) -> String {
        posixFormatter("HH:mm", timeZone: timeZone).string(from: date)
    }
}
