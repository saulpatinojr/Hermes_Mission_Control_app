import Foundation

struct DraftingFloorTeamArea: Equatable, Identifiable {
    var team: String
    var occupants: [LivingOfficeOccupant]
    var summary: LivingOfficeTeamSummary

    var id: String { team }
}

struct DraftingFloorSnapshot: Equatable {
    var orchestrator: LivingOfficeOccupant?
    var teamSummaries: [LivingOfficeTeamSummary]
    var activeTeams: [DraftingFloorTeamArea]
    var alsoHereActive: [LivingOfficeOccupant]
    var alsoHereStandby: [LivingOfficeOccupant]
    var standby: [LivingOfficeOccupant]
    var unassignedTasks: [HermesRequest]

    static func derive(
        office: LivingOfficeSnapshot,
        requests: [HermesRequest],
        requestIndex: AgentRequestIndex? = nil
    ) -> DraftingFloorSnapshot {
        let index = requestIndex ?? AgentRequestIndex(requests: requests)
        let orchestrator = office.occupants.first { Self.isOrchestrator($0) }
        let regularOccupants = office.occupants.filter { !Self.isOrchestrator($0) }
        var teamNames: [String] = []
        for occupant in regularOccupants {
            guard let team = occupant.card.team, !teamNames.contains(team) else { continue }
            teamNames.append(team)
        }

        let teamSummaries = teamNames.map { team -> LivingOfficeTeamSummary in
            let members = regularOccupants.filter { $0.card.team == team }
            return LivingOfficeTeamSummary(
                team: team,
                memberCount: members.count,
                runningCount: members.filter { $0.state == .running }.count,
                blockedCount: members.filter { $0.state == .blocked }.count,
                reviewCount: members.filter { $0.state == .review }.count,
                queuedCount: members.filter { $0.state == .queued }.count,
                doneForNowCount: members.filter { $0.state == .doneForNow }.count,
                idleCount: members.filter { $0.state == .idle }.count)
        }
        let activeTeams = teamSummaries.compactMap { summary -> DraftingFloorTeamArea? in
            let active = regularOccupants.filter {
                $0.card.team == summary.team && Self.isActive($0.state)
            }
            guard !active.isEmpty else { return nil }
            return DraftingFloorTeamArea(team: summary.team, occupants: active, summary: summary)
        }

        let alsoHereActive = office.alsoHere.filter {
            !Self.isOrchestrator($0) && Self.isActive($0.state)
        }
        let alsoHereStandby = office.alsoHere.filter {
            !Self.isOrchestrator($0) && Self.isStandby($0.state)
        }
        let standby = regularOccupants.filter {
            $0.card.team != nil && Self.isStandby($0.state)
        }
        var seenTaskIDs = Set<String>()
        let unassignedTasks = requests.filter { task in
            guard seenTaskIDs.insert(task.id).inserted else { return false }
            return index.canonicalAssignee(for: task) == "unassigned"
                && task.status != .done
                && task.status != .archived
        }

        return DraftingFloorSnapshot(
            orchestrator: orchestrator,
            teamSummaries: teamSummaries,
            activeTeams: activeTeams,
            alsoHereActive: alsoHereActive,
            alsoHereStandby: alsoHereStandby,
            standby: standby,
            unassignedTasks: unassignedTasks)
    }

    private static func isOrchestrator(_ occupant: LivingOfficeOccupant) -> Bool {
        !occupant.card.isDemo
            && occupant.card.callsign != nil
            && occupant.card.sourceOrRole.localizedCaseInsensitiveCompare("agentic-orchestrator")
                == .orderedSame
    }

    private static func isActive(_ state: LivingOfficeState) -> Bool {
        state == .running || state == .blocked || state == .review || state == .queued
    }

    private static func isStandby(_ state: LivingOfficeState) -> Bool {
        state == .doneForNow || state == .idle
    }
}

enum DraftingFloorExceptionLevel: Equatable {
    case calm
    case attention
    case trouble
}

struct DraftingFloorException: Equatable {
    var level: DraftingFloorExceptionLevel
    var itemCount: Int
    var sentence: String?

    static func derive(
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        eventsLoaded: Bool,
        attention: InsightNeedsAttention? = nil
    ) -> DraftingFloorException {
        var seenIDs = Set<String>()
        let uniqueRequests = requests.filter { seenIDs.insert($0.id).inserted }
        let sharedAttention = attention ?? NativeInsights.needsAttention(
            requests: uniqueRequests,
            events: eventsLoaded ? events : [])
        let currentByID = Dictionary(
            uniqueRequests.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        var troubleIDs = Set(sharedAttention.approvalRequired.map(\.id))
        if eventsLoaded {
            for event in sharedAttention.terminalFailures {
                guard let task = currentByID[event.taskId],
                      task.status != .running,
                      task.status != .done,
                      task.status != .archived else { continue }
                troubleIDs.insert(event.taskId)
            }
        }
        let troubleCount = troubleIDs.count
        if troubleCount > 0 {
            return DraftingFloorException(
                level: .trouble,
                itemCount: troubleCount,
                 sentence: "\(troubleCount) \(troubleCount == 1 ? "task needs" : "tasks need") your attention.")
        }
        let attentionIDs = Set(sharedAttention.blocked.map(\.id) + sharedAttention.review.map(\.id))
        let attentionCount = attentionIDs.count
        if attentionCount > 0 {
            return DraftingFloorException(
                level: .attention,
                itemCount: attentionCount,
                sentence: "\(attentionCount) \(attentionCount == 1 ? "task is" : "tasks are") waiting on you.")
        }
        return DraftingFloorException(level: .calm, itemCount: 0, sentence: nil)
    }
}

enum DraftingFloorTriageKind: String, Equatable {
    case approvalRequired
    case blocked
    case stoppedUnexpectedly
    case review

    var label: String {
        switch self {
        case .approvalRequired: "Needs your approval"
        case .blocked: "Stuck"
        case .stoppedUnexpectedly: "Work stopped unexpectedly"
        case .review: "Waiting for review"
        }
    }

    var actions: [DraftingFloorTriageAction] {
        switch self {
        case .approvalRequired, .blocked:
            [.approveAndResume, .comment, .reassign, .open]
        case .stoppedUnexpectedly, .review:
            [.open, .comment]
        }
    }
}

enum DraftingFloorTriageAction: String, CaseIterable, Hashable {
    case approveAndResume
    case comment
    case reassign
    case open

    var label: String {
        switch self {
        case .approveAndResume: "Approve and continue"
        case .comment: "Add note"
        case .reassign: "Change assignee"
        case .open: "Open"
        }
    }
}

struct DraftingFloorTriageItem: Equatable, Identifiable {
    var task: HermesRequest
    var kind: DraftingFloorTriageKind
    var event: HermesBoardEvent?
    var timestampLabel: String?
    var reason: String?

    var id: String { task.id }
    var actions: [DraftingFloorTriageAction] { kind.actions }
}

struct DraftingFloorTriage: Equatable {
    var items: [DraftingFloorTriageItem]

    static func derive(
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        eventsLoaded: Bool,
        taskDetails: [String: HermesTaskDetail]
    ) -> DraftingFloorTriage {
        var seenRequestIDs = Set<String>()
        let uniqueRequests = requests.filter { seenRequestIDs.insert($0.id).inserted }
        let attention = NativeInsights.needsAttention(
            requests: uniqueRequests,
            events: eventsLoaded ? events : [])
        let requestsByID = Dictionary(
            uniqueRequests.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let loadedEvents = eventsLoaded ? events : []
        let approvalEventIDs = Set(
            deriveNotifications(events: loadedEvents)
                .filter { $0.notificationClass == .approvalRequired }
                .map(\.eventId))
        var includedTaskIDs = Set<String>()
        var items: [DraftingFloorTriageItem] = []

        func append(
            task: HermesRequest,
            kind: DraftingFloorTriageKind,
            event: HermesBoardEvent?
        ) {
            guard includedTaskIDs.insert(task.id).inserted else { return }
            let detail = taskDetails[task.id]
            let detailReason = kind == .stoppedUnexpectedly
                ? detail?.failureInfo
                : detail?.blockReason
            let reason = Self.cleanedReason(detailReason)
                ?? Self.cleanedReason(event?.message)
            let eventTime = event.flatMap { HumanTimeFormatter.date(from: $0.createdAt) }
            let createdTime = HumanTimeFormatter.date(from: task.createdAt)
            let timestamp: String?
            if let event, eventTime != nil {
                let eventLabel: String
                switch kind {
                case .approvalRequired: eventLabel = "Approval requested"
                 case .blocked: eventLabel = "Marked stuck"
                case .stoppedUnexpectedly: eventLabel = "Stopped"
                 case .review: eventLabel = "Review requested"
                }
                timestamp = "\(eventLabel) \(HumanTimeFormatter.label(event.createdAt))"
            } else if createdTime != nil {
                timestamp = "Created \(HumanTimeFormatter.label(task.createdAt))"
            } else {
                timestamp = nil
            }
            items.append(DraftingFloorTriageItem(
                task: task,
                kind: kind,
                event: event,
                timestampLabel: timestamp,
                reason: reason))
        }

        let approvalIDs = Set(attention.approvalRequired.map(\.id))
        for task in Self.sortedTasks(attention.approvalRequired) {
            let approvalEvent = loadedEvents
                .filter { $0.taskId == task.id && approvalEventIDs.contains($0.eventId) }
                .max { $0.eventId < $1.eventId }
            append(
                task: task,
                kind: .approvalRequired,
                event: approvalEvent)
        }
        for task in Self.sortedTasks(attention.blocked) where !approvalIDs.contains(task.id) {
            append(
                task: task,
                kind: .blocked,
                event: Self.latestEvent(for: task.id, in: loadedEvents, types: ["blocked"]))
        }

        var seenFailureIDs = Set<String>()
        for event in attention.terminalFailures.sorted(by: { $0.eventId > $1.eventId }) {
            guard seenFailureIDs.insert(event.taskId).inserted,
                  let task = requestsByID[event.taskId],
                  task.status != .running,
                  task.status != .done,
                  task.status != .archived else { continue }
            append(task: task, kind: .stoppedUnexpectedly, event: event)
        }

        for task in Self.sortedTasks(attention.review) {
            append(
                task: task,
                kind: .review,
                event: Self.latestEvent(for: task.id, in: loadedEvents, types: ["review"]))
        }
        return DraftingFloorTriage(items: items)
    }

    private static func sortedTasks(_ tasks: [HermesRequest]) -> [HermesRequest] {
        tasks.sorted {
            $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending
        }
    }

    private static func latestEvent(
        for taskID: String,
        in events: [HermesBoardEvent],
        types: Set<String>?
    ) -> HermesBoardEvent? {
        events
            .filter { event in
                let matchesType = types.map { $0.contains(event.type.lowercased()) } ?? true
                return event.taskId == taskID && matchesType
            }
            .max { $0.eventId < $1.eventId }
    }

    private static func cleanedReason(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw
            .replacingOccurrences(
                of: #"^\s*review-required:\s*"#,
                with: "",
                options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

enum DraftingFloorLinkDirection: Equatable {
    case parent
    case child
}

struct DraftingFloorLink: Equatable, Identifiable {
    var direction: DraftingFloorLinkDirection
    var taskID: String
    var task: HermesRequest?

    var id: String { "\(direction)-\(taskID)" }

    var unresolvedLabel: String? {
        guard task == nil else { return nil }
        switch direction {
        case .parent: return "Parent task isn't in the loaded board."
        case .child: return "Child task isn't in the loaded board."
        }
    }
}

struct DraftingFloorLinks: Equatable {
    var isLoaded: Bool
    var parents: [DraftingFloorLink]
    var children: [DraftingFloorLink]

    static func derive(
        detail: HermesTaskDetail?,
        requests: [HermesRequest]
    ) -> DraftingFloorLinks {
        guard let detail else {
            return DraftingFloorLinks(isLoaded: false, parents: [], children: [])
        }
        let requestsByID = Dictionary(
            requests.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        return DraftingFloorLinks(
            isLoaded: true,
            parents: links(detail.parents, direction: .parent, requestsByID: requestsByID),
            children: links(detail.children, direction: .child, requestsByID: requestsByID))
    }

    private static func links(
        _ ids: [String],
        direction: DraftingFloorLinkDirection,
        requestsByID: [String: HermesRequest]
    ) -> [DraftingFloorLink] {
        var seenIDs = Set<String>()
        return ids.filter { seenIDs.insert($0).inserted }.map {
            DraftingFloorLink(direction: direction, taskID: $0, task: requestsByID[$0])
        }
    }
}
