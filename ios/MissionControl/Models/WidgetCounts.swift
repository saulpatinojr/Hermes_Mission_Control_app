import Foundation

/// The four numbers on the home screen, and when they were true. No task name
/// ever leaves the app for the widget, because anyone near the phone can read
/// it.
struct WidgetCounts: Codable, Equatable {
    var working: Int
    var stuck: Int
    var forYou: Int
    var ready: Int
    var date: Date

    /// "As of 9:40 AM", "As of yesterday, 3:00 PM", "As of Dec 3".
    func asOf(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "h:mm a"
        let clock = formatter.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return "As of \(clock)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "As of yesterday, \(clock)"
        }
        formatter.dateFormat = "MMM d"
        return "As of \(formatter.string(from: date))"
    }

    /// The words change by themselves at midnight, so the widget needs a new
    /// picture then, today and tomorrow.
    static func changes(after now: Date, timeZone: TimeZone = .current) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        return [1, 2].compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
    }
}

/// The place the app and the widget share.
struct WidgetCountsStore {
    static let group = "group.com.hybridcloudworks.missioncontrol"
    static let key = "hermes.widget-counts.v1"
    static let widgetKind = "MissionControlCounts"
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = UserDefaults(suiteName: WidgetCountsStore.group)) {
        self.defaults = defaults
    }

    func load() -> WidgetCounts? {
        defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(WidgetCounts.self, from: $0) }
    }

    /// Says whether the widget has something new to show.
    func save(_ counts: WidgetCounts?) -> Bool {
        let before = load()
        guard let counts, let data = try? JSONEncoder().encode(counts) else {
            defaults?.removeObject(forKey: Self.key)
            return before != nil
        }
        defaults?.set(data, forKey: Self.key)
        guard var before else { return true }
        // The time alone is worth a new picture only now and then.
        let isMuchLater = counts.date.timeIntervalSince(before.date) >= 15 * 60
        before.date = counts.date
        return before != counts || isMuchLater
    }
}
