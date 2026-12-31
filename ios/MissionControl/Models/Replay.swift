import Foundation

/// The real changes since the person last looked, played back in the Office.
/// Every picture is the board as it was; the last one is the board as it is.
struct Replay: Equatable {
    struct Step: Equatable, Identifiable {
        var id: Int
        var taskID: String
        var date: Date
        /// The agent whose desk to look at; nil when nobody had the task.
        var agent: String?
        var words: String
        /// The whole board right after this change.
        var requests: [HermesRequest]
    }

    /// The board before the first change.
    var start: [HermesRequest]
    var steps: [Step]
    /// How many changes there were, also when only the newest ones play.
    var total: Int
    var since: Date

    static let mostSteps = 14
    static let secondsPerStep = 1.6
    /// A shorter look away is not "away".
    static let shortestAbsence: TimeInterval = 10 * 60

    /// "6 changes since 7:10 AM. Watch them play in the office, about 10 seconds."
    func summary(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let time = ConnectionWatch.time(since, now: now, timeZone: timeZone)
        let count = total == 1 ? "1 change" : "\(total) changes"
        let seconds = max(2, Int((Double(steps.count) * Self.secondsPerStep).rounded()))
        let which = steps.count < total ? "Watch the last \(steps.count) play" : total == 1 ? "Watch it play" : "Watch them play"
        return "\(count) since \(time). \(which) in the Office, about \(seconds) seconds."
    }

    static func derive(
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        since: Date,
        now: Date = Date()
    ) -> Replay? {
        var seen = Set<Int>()
        let moments = events
            .filter { seen.insert($0.eventId).inserted }
            .map(BoardMoment.init)
            .filter { moment in
                guard let date = moment.date else { return false }
                return date > since && date <= now
            }
            .sorted { $0.number < $1.number }
        let byID = Dictionary(requests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // "Agent started" right after "Work started" is one change.
        var changes: [(moment: BoardMoment, status: HermesRequestStatus)] = []
        var last: [String: HermesRequestStatus] = [:]
        for moment in moments {
            guard byID[moment.taskID] != nil, let status = after(moment),
                  last[moment.taskID] != status else { continue }
            last[moment.taskID] = status
            changes.append((moment, status))
        }
        guard !changes.isEmpty else { return nil }

        var board = byID
        // Walk back: each task starts where it was before its first change.
        var isFirst = Set<String>()
        for change in changes where isFirst.insert(change.moment.taskID).inserted {
            if let before = before(change.moment) {
                board[change.moment.taskID]?.status = before
            } else {
                board.removeValue(forKey: change.moment.taskID)
            }
        }
        let order = requests.map(\.id)
        func picture() -> [HermesRequest] {
            var used = Set<String>()
            return order.compactMap { used.insert($0).inserted ? board[$0] : nil }
        }

        let start = picture()
        // After its last change a task stands where the board says it is now.
        let lastChange = Dictionary(
            changes.map { ($0.moment.taskID, $0.moment.number) }, uniquingKeysWith: { _, last in last })
        var steps: [Step] = []
        for (moment, status) in changes {
            guard var task = byID[moment.taskID], let date = moment.date else { continue }
            if lastChange[task.id] != moment.number { task.status = status }
            board[task.id] = task
            steps.append(Step(
                id: moment.number,
                taskID: task.id,
                date: date,
                agent: task.isUnassigned ? nil : AgentRoster.canonicalAssignee(task.assignee),
                words: words(task, moment: moment, status: status),
                requests: picture()))
        }
        let shown = Array(steps.suffix(mostSteps))
        let first = shown.count < steps.count ? steps[steps.count - shown.count - 1].requests : start
        return Replay(start: first, steps: shown, total: steps.count, since: since)
    }

    /// Where a change leaves its task, or nil when nobody could see it.
    private static func after(_ moment: BoardMoment) -> HermesRequestStatus? {
        switch moment.type {
        case "created": return .todo
        case "promoted", "unblocked", "reclaimed": return .ready
        case "claimed", "spawned", "run_started": return .running
        case "blocked": return moment.asksForReview ? .review : .blocked
        case "completed": return .done
        case "gave_up", "crashed", "worker_lost": return .blocked
        case "archived": return .archived
        default: return moment.type.contains("review") ? .review : nil
        }
    }

    /// Where the task was just before; nil when it wasn't on the board.
    private static func before(_ moment: BoardMoment) -> HermesRequestStatus? {
        switch moment.type {
        case "created": return nil
        case "promoted": return .todo
        case "unblocked": return .blocked
        case "claimed", "spawned", "run_started": return .ready
        case "archived": return .done
        default: return .running
        }
    }

    private static func words(
        _ task: HermesRequest,
        moment: BoardMoment,
        status: HermesRequestStatus
    ) -> String {
        let name = task.isUnassigned ? "An agent" : NativeHumanCopy.assigneeDisplayName(task.assignee)
        switch status {
        case .triage, .todo: return "New on the board: \(task.title)"
        case .ready: return "Ready to start: \(task.title)"
        case .running: return "\(name) started: \(task.title)"
        case .blocked:
            return moment.type == "blocked"
                ? "\(name) got stuck: \(task.title)"
                : "\(name) stopped unexpectedly: \(task.title)"
        case .review: return "\(name) asked for your review: \(task.title)"
        case .done: return "\(name) finished: \(task.title)"
        case .archived: return "Put away: \(task.title)"
        }
    }
}

/// When the person last had the app in front of them.
struct LastLookStore {
    static let key = "hermes.last-look.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func leave(at date: Date = Date()) {
        defaults.set(date.timeIntervalSince1970, forKey: Self.key)
    }

    /// The time of the last look, when it was long enough ago to count.
    func comeBack(at date: Date = Date()) -> Date? {
        let last = defaults.double(forKey: Self.key)
        guard last > 0 else { return nil }
        let seen = Date(timeIntervalSince1970: last)
        return date.timeIntervalSince(seen) >= Replay.shortestAbsence ? seen : nil
    }
}
