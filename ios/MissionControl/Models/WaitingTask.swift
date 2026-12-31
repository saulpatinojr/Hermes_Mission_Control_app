import Foundation

/// One recorded change on the board, whichever list it came from.
struct BoardMoment: Equatable {
    var number: Int
    var taskID: String
    var type: String
    var message: String
    var payloadText: String
    var date: Date?

    init(_ event: HermesBoardEvent) {
        number = event.eventId
        taskID = event.taskId
        type = event.type.lowercased()
        message = event.message
        payloadText = event.payloadText
        date = HumanTimeFormatter.date(from: event.createdAt)
    }

    /// Older boards leave the number out; `position` keeps their order.
    init(_ event: HermesTaskEvent, position: Int = 0) {
        number = event.eventId ?? position
        taskID = event.taskId
        type = event.type.lowercased()
        message = event.message
        payloadText = event.payloadText
        date = HumanTimeFormatter.date(from: event.createdAt)
    }

    var asksForReview: Bool {
        AgentWords.asksForReview(message) || AgentWords.asksForReview(payloadText)
    }

    /// What the agent wrote with this change, or nil when it wrote nothing.
    var words: String? { AgentWords.words(message: message, payloadText: payloadText) }
}

/// Finds the sentence an agent wrote inside a recorded change.
enum AgentWords {
    private static let reviewMark = #"review-required:\s*"#
    private static let keys = ["reason", "question", "message", "summary", "description", "text", "error"]

    static func asksForReview(_ text: String) -> Bool {
        text.range(of: reviewMark, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func words(message: String, payloadText: String) -> String? {
        if let record = record(payloadText) {
            for key in keys {
                if let value = record[key] as? String, let words = clean(value) { return words }
            }
        }
        // The message can be the whole record, which is for a computer.
        if let record = record(message) {
            for key in keys {
                if let value = record[key] as? String, let words = clean(value) { return words }
            }
            return nil
        }
        guard message != "Task activity recorded." else { return nil }
        return clean(message)
    }

    static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw
            .replacingOccurrences(
                of: #"^\s*"# + reviewMark,
                with: "",
                options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        // "needs_input" is a code, not something an agent said.
        if !value.contains(" "), value.contains("_") { return nil }
        return value
    }

    private static func record(_ text: String) -> [String: Any]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// A task that can't go on until the person answers.
struct WaitingTask: Equatable, Identifiable {
    enum Kind: Equatable {
        /// The work is ready to look at.
        case review
        /// The agent can't go on.
        case stuck
    }

    var task: HermesRequest
    var kind: Kind
    /// The agent's own question or reason, when the board has one.
    var words: String?
    var since: Date?

    var id: String { task.id }

    private var agentName: String {
        task.isUnassigned ? "The agent" : NativeHumanCopy.assigneeDisplayName(task.assignee)
    }

    /// The line under the title. It never invents a reason.
    var line: String {
        switch (kind, words) {
        case (.review, .some(let words)):
            return words.hasSuffix("?") ? "\(agentName) asks: “\(words)”" : "\(agentName) says: “\(words)”"
        case (.review, .none):
            return "\(agentName) would like you to look at it."
        case (.stuck, .some(let words)):
            return words
        case (.stuck, .none):
            return "\(agentName) didn’t say why."
        }
    }

    func tag(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        switch kind {
        case .review:
            return "Waiting for your review"
        case .stuck:
            guard let since else { return "Stuck" }
            return "Stuck since \(HumanTimeFormatter.moment(since, relativeTo: now, timeZone: timeZone))"
        }
    }

    /// Whether a task waits for the person, and for what. `moments` are the
    /// recorded changes loaded so far, for any task and in any order.
    static func derive(
        task: HermesRequest,
        moments: [BoardMoment],
        detail: HermesTaskDetail? = nil,
        time: NativePressureTask? = nil
    ) -> WaitingTask? {
        guard task.status == .blocked || task.status == .review else { return nil }
        let own = moments.filter { $0.taskID == task.id }
        let latest: BoardMoment?
        let kind: Kind
        if task.status == .review {
            latest = own
                .filter { $0.type.contains("review") }
                .max { $0.number < $1.number }
            kind = .review
        } else {
            latest = own
                .filter { ["blocked", "gave_up"].contains($0.type) }
                .max { $0.number < $1.number }
            let asks = latest?.asksForReview
                ?? AgentWords.asksForReview(detail?.blockReason ?? "")
            kind = asks ? .review : .stuck
        }
        let since = time?.currentStateDate(expected: task.status) ?? latest?.date
        return WaitingTask(
            task: task,
            kind: kind,
            words: latest?.words
                ?? AgentWords.clean(detail?.blockReason)
                ?? AgentWords.clean(detail?.failureInfo),
            since: since)
    }

    /// Reviews first, then the longest wait first.
    static func sorted(_ tasks: [WaitingTask]) -> [WaitingTask] {
        tasks.sorted { left, right in
            if left.kind != right.kind { return left.kind == .review }
            switch (left.since, right.since) {
            case (.some(let first), .some(let second)) where first != second: return first < second
            case (.some, .none): return true
            case (.none, .some): return false
            default: return left.id < right.id
            }
        }
    }
}

extension HermesRequest {
    var isUnassigned: Bool { AgentRoster.canonicalAssignee(assignee) == "unassigned" }
}

extension NativePressureTask {
    /// When the task entered the state the board shows. Nil when the board's
    /// own history doesn't lead to that state, since the time would be wrong.
    func currentStateDate(expected status: HermesRequestStatus) -> Date? {
        guard self.status == status.rawValue, reconstructionMatches != false else { return nil }
        return HumanTimeFormatter.date(from: currentStateSince)
    }

    /// Seconds the task spent in any of these states, or nil when none is recorded.
    func seconds(in states: [HermesRequestStatus]) -> Double? {
        guard let times = timeInStateSeconds else { return nil }
        let known = states.compactMap { state -> Double? in
            guard case .seconds(let value)? = times[state.rawValue] else { return nil }
            return value
        }
        return known.isEmpty ? nil : known.reduce(0, +)
    }
}
