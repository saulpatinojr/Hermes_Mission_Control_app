import Foundation

/// One write to the board. An answer is a short list of these.
enum TaskAnswerStep: Equatable {
    case comment(String)
    case unblock
    case assign(String)
    case approveReview(String)
    case sendBackReview(String)
}

/// What the person decided about a task that waits for them.
enum TaskAnswer: Equatable {
    case approve(note: String)
    case sendBack(reason: String)
    case reply(String)
    case giveTo(agent: String, note: String)

    /// The routes a computer needs for finished work that waits in review.
    static let reviewVerbs: Set<String> = ["approve", "send-back"]

    /// The writes for a task in this state, in order. Nil when the answer
    /// doesn't fit the state, or when words are missing.
    func steps(for status: HermesRequestStatus) -> [TaskAnswerStep]? {
        switch self {
        case .approve(let note):
            let words = Self.trimmed(note)
            let comment = words.isEmpty ? "Approved." : "Approved. \(words)"
            switch status {
            case .blocked: return [.comment(comment), .unblock]
            case .review: return [.approveReview(comment)]
            default: return nil
            }
        case .sendBack(let reason):
            let words = Self.trimmed(reason)
            guard !words.isEmpty else { return nil }
            switch status {
            case .blocked: return [.comment("Not approved yet. Please change this first: \(words)"), .unblock]
            case .review: return [.sendBackReview(words)]
            default: return nil
            }
        case .reply(let text):
            let words = Self.trimmed(text)
            guard !words.isEmpty, status == .blocked else { return nil }
            return [.comment(words), .unblock]
        case .giveTo(let agent, let note):
            let name = Self.trimmed(agent)
            guard !name.isEmpty, status != .done, status != .archived, status != .running else { return nil }
            let words = Self.trimmed(note)
            var steps: [TaskAnswerStep] = words.isEmpty ? [] : [.comment(words)]
            steps.append(.assign(name))
            if status == .blocked { steps.append(.unblock) }
            return steps
        }
    }

    /// Everything the answer needs to be allowed to do.
    func actions(for status: HermesRequestStatus) -> [NativeWriteAction] {
        switch self {
        case .approve, .sendBack, .reply:
            return [.approveAndResume]
        case .giveTo:
            return status == .blocked ? [.reassign, .approveAndResume] : [.reassign]
        }
    }

    /// What to tell the person once the board has accepted it.
    func sentMessage(for task: HermesRequest) -> String {
        let name = task.isUnassigned
            ? "The agent"
            : NativeHumanCopy.assigneeDisplayName(task.assignee)
        switch self {
        case .approve:
            return task.status == .review
                ? "Approved. The task is finished."
                : "Approved. \(name) carries on."
        case .sendBack:
            return "Sent back. \(name) gets your reason."
        case .reply:
            return "Sent. \(name) carries on with your answer."
        case .giveTo(let agent, _):
            return "\(NativeHumanCopy.assigneeDisplayName(agent)) has the task now."
        }
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The task as the person saw it when they decided. It is compared with the
/// board right before sending, so an answer never lands on a newer version.
struct TaskSeen: Equatable {
    var taskID: String
    var status: HermesRequestStatus
    var assignee: String
    var runCount: Int?

    init(task: HermesRequest, detail: HermesTaskDetail?) {
        taskID = task.id
        status = task.status
        assignee = task.assignee
        runCount = detail?.runCount
    }

    /// Plain words for what changed, or nil when it is still the same task.
    func change(since now: HermesTaskDetail) -> String? {
        if now.request.status != status {
            return "The task changed while you were reading. It is now “\(now.request.status.label)”, so nothing was sent."
        }
        if AgentRoster.canonicalAssignee(now.request.assignee) != AgentRoster.canonicalAssignee(assignee) {
            let name = NativeHumanCopy.assigneeDisplayName(now.request.assignee)
            return "The task went to someone else while you were reading. It is now with \(name), so nothing was sent."
        }
        if let runCount, now.runCount > runCount {
            return "The agent worked on this again after you opened it, so nothing was sent. Read the latest version first."
        }
        return nil
    }
}
