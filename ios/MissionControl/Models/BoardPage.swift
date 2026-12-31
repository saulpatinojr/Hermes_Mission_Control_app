import Foundation

enum BoardChip: String, CaseIterable, Identifiable {
    case all
    case waitingOnYou
    case stuck
    case today

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "All"
        case .waitingOnYou: "Waiting on you"
        case .stuck: "Stuck"
        case .today: "Today"
        }
    }
}

/// One task and the short line under its title.
struct BoardLine: Equatable, Identifiable {
    var task: HermesRequest
    var tag: String
    var words: String
    var date: Date?

    var id: String { task.id }
}

/// The work board, in the order a person needs it.
struct BoardPageModel: Equatable {
    var needsYou: [WaitingTask]
    var working: [BoardLine]
    var nextUp: [BoardLine]
    var finishedToday: [BoardLine]
    /// Finished before today, or on a day the board doesn't give.
    var finishedEarlier: [BoardLine]
    var putAway: [BoardLine]

    var isEmpty: Bool {
        needsYou.isEmpty && working.isEmpty && nextUp.isEmpty
            && finishedToday.isEmpty && finishedEarlier.isEmpty && putAway.isEmpty
    }

    /// The line under a task wherever it stands on the board.
    func words(for task: HermesRequest) -> String {
        if let waiting = needsYou.first(where: { $0.id == task.id }) { return waiting.line }
        for lines in [working, nextUp, finishedToday, finishedEarlier, putAway] {
            if let line = lines.first(where: { $0.id == task.id }) { return line.words }
        }
        return Self.name(of: task)
    }

    static func derive(
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        details: [String: HermesTaskDetail] = [:],
        pressure: NativePressureSnapshot? = nil,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> BoardPageModel {
        var seen = Set<String>()
        let tasks = requests.filter { seen.insert($0.id).inserted }
        let moments = Dictionary(grouping: events.map(BoardMoment.init), by: \.taskID)
        let times = Dictionary(
            (pressure?.tasks ?? []).compactMap { task in task.taskID.map { ($0, task) } },
            uniquingKeysWith: { first, _ in first })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        var model = BoardPageModel(
            needsYou: [], working: [], nextUp: [],
            finishedToday: [], finishedEarlier: [], putAway: [])
        for task in tasks {
            let own = moments[task.id] ?? []
            let time = times[task.id]
            switch task.status {
            case .blocked, .review:
                if let waiting = WaitingTask.derive(
                    task: task, moments: own, detail: details[task.id], time: time) {
                    model.needsYou.append(waiting)
                }
            case .running:
                model.working.append(workingLine(task, moments: own, time: time, now: now))
            case .triage, .todo, .ready:
                model.nextUp.append(nextLine(task, now: now, timeZone: timeZone))
            case .done:
                let line = finishedLine(task, moments: own, time: time, now: now, timeZone: timeZone)
                if let date = line.date, calendar.isDate(date, inSameDayAs: now) {
                    model.finishedToday.append(line)
                } else {
                    model.finishedEarlier.append(line)
                }
            case .archived:
                model.putAway.append(BoardLine(
                    task: task,
                    tag: task.status.label,
                    words: name(of: task),
                    date: HumanTimeFormatter.date(from: task.createdAt)))
            }
        }
        model.needsYou = WaitingTask.sorted(model.needsYou)
        model.working = newestFirst(model.working)
        // What can start comes before what still waits for something.
        model.nextUp = model.nextUp.filter { $0.task.status == .ready }
            + model.nextUp.filter { $0.task.status != .ready }
        model.finishedToday = newestFirst(model.finishedToday)
        model.finishedEarlier = newestFirst(model.finishedEarlier)
        model.putAway = newestFirst(model.putAway)
        return model
    }

    /// "Spidey, 9:21 AM, took 18 minutes"
    static func finishedLine(
        _ task: HermesRequest,
        moments: [BoardMoment],
        time: NativePressureTask?,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> BoardLine {
        let date = time?.currentStateDate(expected: .done)
            ?? moments.filter { $0.type == "completed" }.max { $0.number < $1.number }?.date
        var parts = [name(of: task)]
        if let date { parts.append(HumanTimeFormatter.moment(date, relativeTo: now, timeZone: timeZone)) }
        if let seconds = time?.seconds(in: [.running]), seconds >= 1 {
            parts.append("took \(NativeDurationFormatter.label(seconds))")
        }
        return BoardLine(task: task, tag: "Finished", words: parts.joined(separator: ", "), date: date)
    }

    private static func workingLine(
        _ task: HermesRequest,
        moments: [BoardMoment],
        time: NativePressureTask?,
        now: Date
    ) -> BoardLine {
        let start = HumanTimeFormatter.date(from: time?.activeRun?.startedAt)
            ?? time?.currentStateDate(expected: .running)
            ?? moments.filter { $0.type == "claimed" }.max { $0.number < $1.number }?.date
        let words: String
        if let start, now.timeIntervalSince(start) >= 60 {
            words = "\(name(of: task)), \(NativeDurationFormatter.label(now.timeIntervalSince(start))) so far"
        } else if start != nil {
            words = "\(name(of: task)), just started"
        } else {
            words = "\(name(of: task)), working now"
        }
        return BoardLine(task: task, tag: task.status.label, words: words, date: start)
    }

    private static func nextLine(_ task: HermesRequest, now: Date, timeZone: TimeZone) -> BoardLine {
        let words: String
        if task.status == .ready {
            words = "\(name(of: task)), ready to start"
        } else {
            words = "\(name(of: task)), added "
                + HumanTimeFormatter.label(task.createdAt, relativeTo: now, timeZone: timeZone)
        }
        return BoardLine(
            task: task,
            tag: task.status.label,
            words: words,
            date: HumanTimeFormatter.date(from: task.createdAt))
    }

    private static func name(of task: HermesRequest) -> String {
        task.isUnassigned ? "No agent yet" : NativeHumanCopy.assigneeDisplayName(task.assignee)
    }

    private static func newestFirst(_ lines: [BoardLine]) -> [BoardLine] {
        lines.sorted { left, right in
            switch (left.date, right.date) {
            case (.some(let first), .some(let second)) where first != second: return first > second
            case (.some, .none): return true
            case (.none, .some): return false
            default: return left.id < right.id
            }
        }
    }
}

/// How long a task spent waiting to start, being worked on and waiting for
/// the person.
struct TaskTimeModel: Equatable {
    enum Part: String, CaseIterable, Identifiable {
        case waitingToStart
        case working
        case stuck
        case waitingForYou

        var id: String { rawValue }

        var label: String {
            switch self {
            case .waitingToStart: "Waiting to start"
            case .working: "Working"
            case .stuck: "Stuck"
            case .waitingForYou: "Waiting for you"
            }
        }
    }

    struct Segment: Equatable, Identifiable {
        var part: Part
        var seconds: Double
        var id: String { part.rawValue }
    }

    var segments: [Segment]
    var total: Double { segments.reduce(0) { $0 + $1.seconds } }

    /// From the board's own history when it reports one, otherwise from the
    /// work sessions. Nil when neither says anything.
    static func derive(
        task: HermesRequest,
        waiting: WaitingTask?,
        time: NativePressureTask?,
        runs: [HermesRun],
        now: Date = Date()
    ) -> TaskTimeModel? {
        if let time, let first = make([
            (.waitingToStart, time.seconds(in: [.triage, .todo, .ready])),
            (.working, time.seconds(in: [.running])),
            // A block is one or the other; the open one says which it is.
            (waiting?.kind == .stuck ? .stuck : .waitingForYou, time.seconds(in: [.blocked])),
            (.waitingForYou, time.seconds(in: [.review])),
        ]) {
            return first
        }
        let sessions = runs.compactMap { run -> (start: Date, end: Date)? in
            guard let start = HumanTimeFormatter.date(from: run.startedAt) else { return nil }
            let end = HumanTimeFormatter.date(from: run.finishedAt)
                ?? (run.status == .running ? now : start)
            return (start, max(start, end))
        }
        guard let firstStart = sessions.map({ $0.start }).min() else { return nil }
        let created = HumanTimeFormatter.date(from: task.createdAt)
        return make([
            (.waitingToStart, created.map { max(0, firstStart.timeIntervalSince($0)) }),
            (.working, sessions.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }),
        ])
    }

    private static func make(_ values: [(Part, Double?)]) -> TaskTimeModel? {
        var totals: [Part: Double] = [:]
        for (part, seconds) in values {
            if let seconds, seconds >= 1 { totals[part, default: 0] += seconds }
        }
        let segments = Part.allCases.compactMap { part in
            totals[part].map { Segment(part: part, seconds: $0) }
        }
        return segments.isEmpty ? nil : TaskTimeModel(segments: segments)
    }
}

/// "What happened" on the task page: the changes a person would name, newest
/// first, without the signs of life in between.
struct TaskHappening: Equatable, Identifiable {
    enum Tone: Equatable { case ready, working, stuck, review, quiet }

    var id: String
    var title: String
    var words: String?
    var tone: Tone
    var createdAt: String

    static func list(_ events: [HermesTaskEvent]) -> [TaskHappening] {
        var result: [TaskHappening] = []
        for (position, event) in events.enumerated() {
            guard let next = make(event, position: position) else { continue }
            // "Agent started" right beside "Work started" is one change.
            if let last = result.last, last.title == next.title, last.words == next.words { continue }
            result.append(next)
        }
        return result
    }

    private static func make(_ event: HermesTaskEvent, position: Int) -> TaskHappening? {
        let moment = BoardMoment(event, position: position)
        func entry(_ title: String, _ tone: Tone, _ words: String? = nil) -> TaskHappening {
            TaskHappening(
                id: event.id, title: title, words: words, tone: tone, createdAt: event.createdAt)
        }
        switch moment.type {
        case "heartbeat", "commented", "comment": return nil
        case "created": return entry("Added to the board", .ready)
        case "promoted": return entry("Ready to start", .ready)
        case "claimed", "spawned", "run_started": return entry("Started working", .working)
        case "blocked":
            return moment.asksForReview
                ? entry("Asked for your review", .review, moment.words)
                : entry("Got stuck", .stuck, moment.words)
        case "unblocked": return entry("Could go on again", .ready)
        case "completed": return entry("Finished", .working, moment.words)
        case "archived": return entry("Put away", .quiet)
        case "reclaimed": return entry("Went back in line", .ready)
        case "crashed", "worker_lost": return entry("Stopped unexpectedly", .stuck, moment.words)
        case "gave_up": return entry("Gave up after several tries", .stuck, moment.words)
        case "rate_limited": return entry("Had to wait for the AI model", .quiet)
        default:
            if moment.type.contains("review") {
                return entry("Asked for your review", .review, moment.words)
            }
            if moment.type.contains("assign") {
                return entry("Given to another agent", .ready)
            }
            return entry(NativeHumanCopy.eventLabel(event.type), .quiet)
        }
    }
}
