import Foundation

/// One thing worth knowing afterwards: a task finished, failed, got stuck or
/// came to the person for a review.
struct HistoryEntry: Equatable, Identifiable {
    enum Kind: String, CaseIterable, Equatable {
        case finished
        case failed
        case stuck
        case review

        var label: String {
            switch self {
            case .finished: "Finished"
            case .failed: "Failed"
            case .stuck: "Got stuck"
            case .review: "Asked for your review"
            }
        }
    }

    var id: Int
    var kind: Kind
    var taskID: String
    var title: String
    /// Nil when neither the board nor the event says who did it.
    var assignee: String?
    var words: String?
    var date: Date

    static func kind(of moment: BoardMoment) -> Kind? {
        switch moment.type {
        case "completed": return .finished
        case "gave_up", "worker_lost", "protocol_violation": return .failed
        case "blocked": return moment.asksForReview ? .review : .stuck
        default: return moment.type.contains("review") ? .review : nil
        }
    }
}

struct HistoryDay: Equatable, Identifiable {
    var start: Date
    /// "Today", or the short weekday.
    var name: String
    var number: String?
    /// For the heading: "Today, Thursday" or "Wednesday, Dec 30".
    var title: String

    var id: Date { start }

    static func lastDays(_ count: Int, now: Date = Date(), timeZone: TimeZone = .current) -> [HistoryDay] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        func text(_ date: Date, _ format: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            return formatter.string(from: date)
        }
        let today = calendar.startOfDay(for: now)
        return (0..<max(1, count)).compactMap { back in
            guard let start = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            return HistoryDay(
                start: start,
                name: back == 0 ? "Today" : text(start, "EEE"),
                number: back == 0 ? nil : text(start, "d"),
                title: back == 0 ? "Today, \(text(start, "EEEE"))" : text(start, "EEEE, MMM d"))
        }
    }
}

struct HistoryPageModel: Equatable {
    var entries: [HistoryEntry]
    /// False while older changes of this day are still to be loaded.
    var isWholeDay: Bool

    func count(_ kind: HistoryEntry.Kind) -> Int {
        entries.filter { $0.kind == kind }.count
    }

    static func derive(
        day: HistoryDay,
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        hasOlderEvents: Bool,
        pressure: NativePressureSnapshot? = nil,
        timeZone: TimeZone = .current
    ) -> HistoryPageModel {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let requestsByID = Dictionary(requests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let times = Dictionary(
            (pressure?.tasks ?? []).compactMap { task in task.taskID.map { ($0, task) } },
            uniquingKeysWith: { first, _ in first })
        var seen = Set<Int>()
        let entries = events.compactMap { event -> HistoryEntry? in
            let moment = BoardMoment(event)
            guard let kind = HistoryEntry.kind(of: moment),
                  let date = moment.date,
                  calendar.isDate(date, inSameDayAs: day.start),
                  seen.insert(event.eventId).inserted else { return nil }
            let request = requestsByID[event.taskId]
            let actor = event.actor == "System" ? nil : event.actor
            return HistoryEntry(
                id: event.eventId,
                kind: kind,
                taskID: event.taskId,
                title: request?.title ?? event.taskTitle,
                assignee: request?.assignee ?? actor,
                words: words(kind, moment: moment, time: times[event.taskId]),
                date: date)
        }.sorted { $0.id > $1.id }
        let oldest = events.compactMap { HumanTimeFormatter.date(from: $0.createdAt) }.min()
        return HistoryPageModel(
            entries: entries,
            isWholeDay: !hasOlderEvents || (oldest.map { $0 < day.start } ?? false))
    }

    /// One short line: how long it took, or why it stopped.
    private static func words(
        _ kind: HistoryEntry.Kind,
        moment: BoardMoment,
        time: NativePressureTask?
    ) -> String? {
        let worked = time?.seconds(in: [.running]).flatMap { $0 >= 60 ? NativeDurationFormatter.label($0) : nil }
        switch kind {
        case .finished: return worked.map { "Took \($0)" } ?? moment.words
        case .review: return moment.words ?? worked.map { "After \($0) of work" }
        case .stuck, .failed: return moment.words
        }
    }
}

extension HermesBoardEventPage {
    /// The newest page in front of the older changes already loaded, so a
    /// refresh doesn't take an earlier day away. When the two don't meet,
    /// changes are missing in between and only the new page is kept.
    func joined(to older: [HermesBoardEvent], olderNextBefore: String?) -> HermesBoardEventPage {
        guard let oldestNew = events.map(\.eventId).min(),
              let newestOld = older.map(\.eventId).max(),
              newestOld >= oldestNew else { return self }
        let rest = older.filter { $0.eventId < oldestNew }
        guard !rest.isEmpty else { return self }
        return HermesBoardEventPage(events: events + rest, nextBefore: olderNextBefore)
    }
}
