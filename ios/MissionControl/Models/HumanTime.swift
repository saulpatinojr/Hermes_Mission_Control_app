import Foundation

enum HumanTimeFormatter {
    private static let formatterLock = NSLock()
    private static let fractionalISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let standardISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    private static var dateFormatters: [String: DateFormatter] = [:]

    static func label(
        _ rawValue: String?,
        relativeTo now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        guard let date = date(from: rawValue) else { return "time not reported" }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let seconds = now.timeIntervalSince(date)
        if abs(seconds) < 60 { return "just now" }

        if seconds > 0 && seconds < 3_600 {
            let minutes = min(59, max(1, Int((seconds / 60).rounded())))
            return "\(minutes) \(plural(minutes, unit: "minute")) ago"
        }
        if seconds > 0 && seconds < 12 * 3_600 {
            let hours = max(1, Int(seconds / 3_600))
            return "\(hours) \(plural(hours, unit: "hour")) ago"
        }
        if seconds < 0 && abs(seconds) < 3_600 {
            let minutes = min(59, max(1, Int((abs(seconds) / 60).rounded())))
            return "in \(minutes) \(plural(minutes, unit: "minute"))"
        }
        if seconds < 0 && abs(seconds) < 12 * 3_600 {
            let hours = max(1, Int(abs(seconds) / 3_600))
            return "in \(hours) \(plural(hours, unit: "hour"))"
        }

        let dayDifference = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)).day ?? 0
        if dayDifference == 1 {
            return "yesterday at \(clockString(date, timeZone: timeZone))"
        }
        if dayDifference == -1 {
            return "tomorrow at \(clockString(date, timeZone: timeZone))"
        }

        let currentYear = calendar.component(.year, from: now)
        let dateYear = calendar.component(.year, from: date)
        let format = currentYear == dateYear ? "MMM d 'at' h:mm a" : "MMM d, yyyy 'at' h:mm a"
        return formatted(date, format: format, timeZone: timeZone)
    }

    static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        clockString(date, timeZone: timeZone)
    }

    /// A clock time today, "yesterday, 3:00 PM", or the day itself.
    static func moment(
        _ date: Date,
        relativeTo now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if calendar.isDate(date, inSameDayAs: now) {
            return clockString(date, timeZone: timeZone)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday, \(clockString(date, timeZone: timeZone))"
        }
        let sameYear = calendar.component(.year, from: now) == calendar.component(.year, from: date)
        return formatted(date, format: sameYear ? "MMM d" : "MMM d, yyyy", timeZone: timeZone)
    }

    static func date(from rawValue: String?) -> Date? {
        guard let value = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }

        if let epoch = Double(value), epoch.isFinite {
            let seconds = abs(epoch) > 100_000_000_000 ? epoch / 1_000 : epoch
            return Date(timeIntervalSince1970: seconds)
        }

        formatterLock.lock()
        defer { formatterLock.unlock() }
        return standardISOFormatter.date(from: value)
            ?? fractionalISOFormatter.date(from: value)
    }

    private static func plural(_ count: Int, unit: String) -> String {
        count == 1 ? unit : "\(unit)s"
    }

    private static func clockString(_ date: Date, timeZone: TimeZone) -> String {
        formatted(date, format: "h:mm a", timeZone: timeZone)
    }

    private static func formatted(_ date: Date, format: String, timeZone: TimeZone) -> String {
        let key = "\(format)|\(timeZone.identifier)"
        formatterLock.lock()
        defer { formatterLock.unlock() }
        let formatter: DateFormatter
        if let cached = dateFormatters[key] {
            formatter = cached
        } else {
            let created = DateFormatter()
            created.locale = Locale(identifier: "en_US_POSIX")
            created.timeZone = timeZone
            created.dateFormat = format
            dateFormatters[key] = created
            formatter = created
        }
        return formatter.string(from: date)
    }
}
