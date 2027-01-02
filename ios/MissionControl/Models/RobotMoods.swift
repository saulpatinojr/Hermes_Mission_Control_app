import Foundation

extension LivingOfficeState {
    /// The eyes are open while working, look aside while waiting, close
    /// while resting and cross when stuck.
    var robotMood: RobotMood {
        switch self {
        case .running: .awake
        case .blocked: .stuck
        case .review, .queued: .looking
        case .doneForNow, .idle: .resting
        }
    }

    /// The short words under a desk. `label` says the same at more length.
    var deskLabel: String {
        switch self {
        case .running: "Working"
        case .blocked: "Stuck"
        case .review: "Waiting for review"
        case .queued: "Ready or waiting"
        case .doneForNow: "Done for now"
        case .idle: "Nothing assigned"
        }
    }
}

/// The line under "2 tasks need you" on the Office.
enum OfficeNeedsYouCopy {
    static func title(count: Int) -> String {
        count == 1 ? "1 task needs you" : "\(count) tasks need you"
    }

    static func detail(tasks: [HermesRequest], approvalRequiredTaskIDs: Set<String>) -> String {
        let sentences = tasks.prefix(2).map { task -> String in
            let name = NativeHumanCopy.assigneeDisplayName(task.assignee)
            let isUnassigned = AgentRoster.canonicalAssignee(task.assignee) == "unassigned"
            if approvalRequiredTaskIDs.contains(task.id) {
                return isUnassigned ? "A task needs your approval." : "\(name) needs your approval."
            }
            if task.status == .review {
                return isUnassigned ? "A task needs a review." : "\(name) needs a review."
            }
            return isUnassigned ? "A task is stuck." : "\(name) is stuck."
        }
        let remaining = tasks.count - sentences.count
        let more = remaining > 0 ? ["And \(remaining) more."] : []
        return (sentences + more).joined(separator: " ")
    }
}
