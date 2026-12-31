import Foundation

/// A new task on its way to an agent, step by step. The same key is used for
/// every try, so pressing the button twice never makes two tasks.
struct HandOver: Equatable {
    var agent = "cap"
    var title = ""
    var instructions = ""
    let key: String

    init(agent: String? = nil, key: String = UUID().uuidString) {
        if let agent { self.agent = agent }
        self.key = key
    }

    var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var cleanInstructions: String { instructions.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSend: Bool { !cleanTitle.isEmpty && !agent.isEmpty }
    var agentName: String { NativeHumanCopy.assigneeDisplayName(agent) }

    /// Whether the agent has begun, going by what the board shows.
    static func isStarted(_ task: HermesRequest?) -> Bool {
        guard let task else { return false }
        switch task.status {
        case .running, .blocked, .review, .done: return true
        case .triage, .todo, .ready, .archived: return false
        }
    }
}
