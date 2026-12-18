import Foundation

enum WorkloadCounter: String, CaseIterable, Equatable, Identifiable {
    case workingNow
    case linedUp
    case stuck
    case waitingForReview
    case unassigned
    case stoppedUnexpectedly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .workingNow: "Working now"
        case .linedUp: "Ready or waiting"
        case .stuck: "Stuck"
        case .waitingForReview: "Waiting for review"
        case .unassigned: "No one is assigned"
        case .stoppedUnexpectedly: "Work stopped unexpectedly (in the activity we’ve loaded)"
        }
    }
}

enum WorkloadLevel: String, Equatable {
    case quiet
    case steady
    case pilingUp
    case needsYou

    var label: String {
        switch self {
        case .quiet: "Not much active work"
        case .steady: "Work is moving"
        case .pilingUp: "More work is waiting"
        case .needsYou: "Needs your attention"
        }
    }
}

struct WorkloadCounterValue: Equatable, Identifiable {
    var counter: WorkloadCounter
    /// `nil` means the activity page has not been loaded, not that the count is zero.
    var tasks: [HermesRequest]?

    var id: String { counter.id }
    var count: Int? { tasks?.count }
}

struct NativeWorkloadSnapshot: Equatable {
    var counters: [WorkloadCounterValue]
    var approvalRequiredCount: Int
    var activeTaskCount: Int
    var level: WorkloadLevel

    func counter(_ kind: WorkloadCounter) -> WorkloadCounterValue? {
        counters.first { $0.counter == kind }
    }

    static func derive(
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        eventsLoaded: Bool,
        attention: InsightNeedsAttention? = nil,
        requestIndex: AgentRequestIndex? = nil
    ) -> NativeWorkloadSnapshot {
        var seenRequestIDs = Set<String>()
        let uniqueRequests = requests.filter { seenRequestIDs.insert($0.id).inserted }
        let index = requestIndex ?? AgentRequestIndex(requests: requests)
        let active = uniqueRequests.filter {
            $0.status != .done && $0.status != .archived
        }
        let working = uniqueRequests.filter { $0.status == .running }
        let linedUp = uniqueRequests.filter {
            $0.status == .triage || $0.status == .todo || $0.status == .ready
        }
        let stuck = uniqueRequests.filter { $0.status == .blocked }
        let review = uniqueRequests.filter { $0.status == .review }
        let unassigned = active.filter {
            index.canonicalAssignee(for: $0).caseInsensitiveCompare("unassigned") == .orderedSame
        }

        let sharedAttention = attention ?? NativeInsights.needsAttention(
            requests: uniqueRequests,
            events: eventsLoaded ? events : [])
        let approvalIDs = Set(sharedAttention.approvalRequired.map(\.id))
        let currentByID = Dictionary(
            uniqueRequests.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        var stoppedIDs = Set<String>()
        if eventsLoaded {
            for event in sharedAttention.terminalFailures {
                guard let current = currentByID[event.taskId],
                      current.status != .running,
                      current.status != .done,
                      current.status != .archived else { continue }
                stoppedIDs.insert(current.id)
            }
        }
        let stopped = uniqueRequests.filter { stoppedIDs.contains($0.id) }

        let level: WorkloadLevel
        if !stuck.isEmpty || !approvalIDs.isEmpty || !stopped.isEmpty {
            level = .needsYou
        } else if active.isEmpty {
            level = .quiet
        } else if linedUp.count + unassigned.count > working.count {
            level = .pilingUp
        } else if unassigned.isEmpty {
            level = .steady
        } else {
            // Unassigned work still needs an owner even below the pile-up threshold.
            level = .needsYou
        }

        var counters = [
            WorkloadCounterValue(counter: .workingNow, tasks: working),
            WorkloadCounterValue(counter: .linedUp, tasks: linedUp),
            WorkloadCounterValue(counter: .stuck, tasks: stuck),
            WorkloadCounterValue(counter: .waitingForReview, tasks: review),
            WorkloadCounterValue(counter: .unassigned, tasks: unassigned),
        ]
        counters.append(WorkloadCounterValue(
            counter: .stoppedUnexpectedly,
            tasks: eventsLoaded ? stopped : nil))

        return NativeWorkloadSnapshot(
            counters: counters,
            approvalRequiredCount: approvalIDs.count,
            activeTaskCount: active.count,
            level: level)
    }
}
