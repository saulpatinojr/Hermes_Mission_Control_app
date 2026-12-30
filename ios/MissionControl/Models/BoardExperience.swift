import Foundation

enum BoardTeamFilter: String, CaseIterable, Identifiable {
    case all
    case xMen
    case avengers
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "All groups"
        case .xMen: "X-Men"
        case .avengers: "Avengers"
        case .other: "Other"
        }
    }
}

struct BoardAgentFilterOption: Identifiable, Equatable {
    var id: String
    var label: String
}

struct BoardTaskFilters: Equatable {
    var query = ""
    var team: BoardTeamFilter = .all
    var status: HermesRequestStatus?
    var assignee: String?

    var hasFilters: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || team != .all
            || status != nil
            || assignee != nil
    }
}

enum NativeBoardSearch {
    static func filter(
        _ requests: [HermesRequest],
        using filters: BoardTaskFilters,
        requestIndex: AgentRequestIndex? = nil
    ) -> [HermesRequest] {
        let index = requestIndex ?? AgentRequestIndex(requests: requests)
        let query = filters.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return requests.enumerated().compactMap { position, request -> HermesRequest? in
            let canonical = index.canonicalAssignee(at: position)
                ?? AgentRoster.canonicalAssignee(request.assignee)
            if let status = filters.status, request.status != status { return nil }
            if let assignee = filters.assignee, canonical != assignee { return nil }

            let profile = AgentRoster.profile(callsign: canonical)
            if filters.team != .all {
                let team = profile?.team
                let matchesTeam: Bool
                switch filters.team {
                case .all: matchesTeam = true
                case .xMen: matchesTeam = team == "X-Men"
                case .avengers: matchesTeam = team == "Avengers"
                case .other: matchesTeam = team == nil
                }
                if !matchesTeam { return nil }
            }

            guard !query.isEmpty else { return request }
            let searchable = [
                request.title,
                request.assignee,
                profile?.callsign ?? "",
                profile?.source ?? "",
            ]
            return searchable.contains {
                $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            } ? request : nil
        }
    }

    static func agentOptions(
        _ requests: [HermesRequest],
        requestIndex: AgentRequestIndex? = nil
    ) -> [BoardAgentFilterOption] {
        let index = requestIndex ?? AgentRequestIndex(requests: requests)
        let names = Set(index.requestsByCanonicalAssignee.keys)
        return names.map { name in
            let label: String
            if name == "unassigned" {
                label = "Unassigned"
            } else if let profile = AgentRoster.profile(callsign: name) {
                label = NativeHumanCopy.agentDisplayName(profile.callsign)
            } else {
                label = name.capitalized
            }
            return BoardAgentFilterOption(id: name, label: label)
        }.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }
}

struct NativeBoardBrief: Equatable {
    var needsAttentionCount: Int
    var runningTasks: [HermesRequest]
    var recentlyFinished: [HermesBoardEvent]
    var recentActivity: [InsightActivity]
    var loadedEventCount: Int
    var eventsAvailable: Bool

    var isAllQuiet: Bool {
        eventsAvailable
            && needsAttentionCount == 0
            && runningTasks.isEmpty
            && recentActivity.isEmpty
    }

    static func derive(
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        eventsAvailable: Bool,
        activityLimit: Int = 3
    ) -> NativeBoardBrief {
        let activity = NativeInsights.worthyActivity(events)
        let finished = activity
            .filter { $0.kind == .completed }
            .map(\.event)
            .prefix(max(0, activityLimit))
        return NativeBoardBrief(
            needsAttentionCount: requests.filter { $0.status == .blocked || $0.status == .review }.count,
            runningTasks: requests.filter { $0.status == .running },
            recentlyFinished: Array(finished),
            recentActivity: Array(activity.prefix(max(0, activityLimit))),
            loadedEventCount: events.count,
            eventsAvailable: eventsAvailable)
    }
}

struct NativeBoardStatusGroup: Equatable, Identifiable {
    var status: HermesRequestStatus
    var tasks: [HermesRequest]

    var id: HermesRequestStatus { status }
}

struct NativeBoardScreenModel: Equatable {
    var filteredRequests: [HermesRequest]
    var groups: [NativeBoardStatusGroup]
    var agentOptions: [BoardAgentFilterOption]
    var brief: NativeBoardBrief

    static func derive(
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        eventsAvailable: Bool,
        filters: BoardTaskFilters
    ) -> NativeBoardScreenModel {
        let requestIndex = AgentRequestIndex(requests: requests)
        let filtered = NativeBoardSearch.filter(
            requests,
            using: filters,
            requestIndex: requestIndex)
        var tasksByStatus: [HermesRequestStatus: [HermesRequest]] = [:]
        for request in filtered {
            tasksByStatus[request.status, default: []].append(request)
        }
        let groups = HermesRequestStatus.columnOrder.compactMap { status -> NativeBoardStatusGroup? in
            let tasks = tasksByStatus[status] ?? []
            return tasks.isEmpty ? nil : NativeBoardStatusGroup(status: status, tasks: tasks)
        }
        return NativeBoardScreenModel(
            filteredRequests: filtered,
            groups: groups,
            agentOptions: NativeBoardSearch.agentOptions(requests, requestIndex: requestIndex),
            brief: NativeBoardBrief.derive(
                requests: requests,
                events: events,
                eventsAvailable: eventsAvailable))
    }
}

struct AgentRecentWork: Equatable {
    var openTasks: [HermesRequest]
    var recentlyDone: [HermesRequest]

    static let empty = AgentRecentWork(openTasks: [], recentlyDone: [])

    static func derive(
        profileName: String,
        requests: [HermesRequest],
        doneLimit: Int = 5
    ) -> AgentRecentWork {
        derive(
            profileName: profileName,
            requestIndex: AgentRequestIndex(requests: requests),
            doneLimit: doneLimit)
    }

    static func derive(
        profileName: String,
        requestIndex: AgentRequestIndex,
        doneLimit: Int = 5
    ) -> AgentRecentWork {
        let target = AgentRoster.canonicalAssignee(profileName)
        let assigned = requestIndex.requests(matchingCanonicalAssignee: target)
        let open = assigned.filter { $0.status != .done && $0.status != .archived }
        let datedDone: [(request: HermesRequest, date: Date?)] =
            assigned.compactMap { request -> (request: HermesRequest, date: Date?)? in
                guard request.status == .done else { return nil }
                return (request: request, date: HumanTimeFormatter.date(from: request.createdAt))
            }
        let done = datedDone.sorted { left, right in
            if let leftDate = left.date, let rightDate = right.date {
                return leftDate > rightDate
            }
            if left.date != nil && right.date == nil { return true }
            if left.date == nil && right.date != nil { return false }
            if left.request.createdAt != right.request.createdAt {
                return left.request.createdAt > right.request.createdAt
            }
            return false
        }.prefix(max(0, doneLimit)).map(\.request)
        return AgentRecentWork(openTasks: open, recentlyDone: Array(done))
    }
}

struct AgentRosterScreenModel: Equatable {
    var cards: [AgentRosterCard]
    var recentWorkByCardID: [String: AgentRecentWork]
    var requestIndex: AgentRequestIndex

    func recentWork(for card: AgentRosterCard) -> AgentRecentWork {
        recentWorkByCardID[card.id] ?? .empty
    }

    static func derive(
        agents: [HermesAgent],
        requests: [HermesRequest],
        isDemo: Bool
    ) -> AgentRosterScreenModel {
        let requestIndex = AgentRequestIndex(requests: requests)
        let cards = AgentRoster.makeCards(
            agents: agents,
            requestIndex: requestIndex,
            isDemo: isDemo)
        var recentWork: [String: AgentRecentWork] = [:]
        for card in cards where recentWork[card.id] == nil {
            let profileName = card.callsign ?? card.displayName
            recentWork[card.id] = AgentRecentWork.derive(
                profileName: profileName,
                requestIndex: requestIndex)
        }
        return AgentRosterScreenModel(
            cards: cards,
            recentWorkByCardID: recentWork,
            requestIndex: requestIndex)
    }
}

enum NativeBoardShareSummary {
    static func make(
        environmentName: String,
        connection: ConnectionState,
        eventStreamState: EventStreamState,
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        eventsAvailable: Bool,
        brief: NativeBoardBrief? = nil,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let boardBrief = brief ?? NativeBoardBrief.derive(
            requests: requests,
            events: events,
            eventsAvailable: eventsAvailable)
        let doneCount = requests.filter { $0.status == .done }.count
        let statusLabel = NativeStatusPresentation.derive(
            connection: connection,
            eventStream: eventStreamState).badgeTitle
        var lines = [
            "Work board summary",
            "\(environmentName) · \(statusLabel)",
            needsLine(boardBrief.needsAttentionCount),
            doneLine(doneCount),
        ]

        if boardBrief.runningTasks.isEmpty {
            lines.append("Work happening now: no tasks.")
        } else {
            lines.append("Work happening now:")
            lines.append(contentsOf: boardBrief.runningTasks.map { task in
                "\(NativeHumanCopy.assigneeDisplayName(task.assignee)) is working on “\(task.title)”."
            })
        }

        if eventsAvailable {
            lines.append("Recent finished work from \(boardBrief.loadedEventCount) activity updates available:")
            if boardBrief.recentlyFinished.isEmpty {
                lines.append("No finished tasks appear in the available activity.")
            } else {
                lines.append(contentsOf: boardBrief.recentlyFinished.map {
                    "Finished “\($0.taskTitle)” \(HumanTimeFormatter.label($0.createdAt, relativeTo: now, timeZone: timeZone))."
                })
            }
        } else {
            lines.append("Recent activity isn't available in this view.")
        }
        return lines.joined(separator: "\n")
    }

    private static func needsLine(_ count: Int) -> String {
        count == 1 ? "1 task needs attention." : "\(count) tasks need attention."
    }

    private static func doneLine(_ count: Int) -> String {
        "Finished tasks on this board: \(count)."
    }

}
