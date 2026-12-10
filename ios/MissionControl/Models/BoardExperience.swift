import Foundation

enum BoardTeamFilter: String, CaseIterable, Identifiable {
    case all
    case xMen
    case avengers
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "All teams"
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
    static func filter(_ requests: [HermesRequest], using filters: BoardTaskFilters) -> [HermesRequest] {
        let query = filters.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return requests.filter { request in
            if let status = filters.status, request.status != status { return false }
            let canonical = AgentRoster.canonicalAssignee(request.assignee)
            if let assignee = filters.assignee, canonical != assignee { return false }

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
                if !matchesTeam { return false }
            }

            guard !query.isEmpty else { return true }
            let searchable = [
                request.title,
                request.assignee,
                profile?.callsign ?? "",
                profile?.source ?? "",
            ]
            return searchable.contains {
                $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    static func agentOptions(_ requests: [HermesRequest]) -> [BoardAgentFilterOption] {
        let names = Set(requests.map { AgentRoster.canonicalAssignee($0.assignee) })
        return names.map { name in
            let label: String
            if name == "unassigned" {
                label = "Unassigned"
            } else if let profile = AgentRoster.profile(callsign: name) {
                label = profile.callsign.capitalized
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

struct AgentRecentWork: Equatable {
    var openTasks: [HermesRequest]
    var recentlyDone: [HermesRequest]

    static func derive(
        profileName: String,
        requests: [HermesRequest],
        doneLimit: Int = 5
    ) -> AgentRecentWork {
        let target = AgentRoster.canonicalAssignee(profileName)
        let assigned = requests.filter {
            AgentRoster.canonicalAssignee($0.assignee)
                .localizedCaseInsensitiveCompare(target) == .orderedSame
        }
        let open = assigned.filter { $0.status != .done && $0.status != .archived }
        let done = assigned
            .filter { $0.status == .done }
            .sorted(by: newestCreatedFirst)
            .prefix(max(0, doneLimit))
        return AgentRecentWork(openTasks: open, recentlyDone: Array(done))
    }

    private static func newestCreatedFirst(_ lhs: HermesRequest, _ rhs: HermesRequest) -> Bool {
        switch (HumanTimeFormatter.date(from: lhs.createdAt), HumanTimeFormatter.date(from: rhs.createdAt)) {
        case let (left?, right?): return left > right
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return lhs.createdAt > rhs.createdAt
        }
    }
}

enum NativeBoardShareSummary {
    static func make(
        environmentName: String,
        connection: ConnectionState,
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        eventsAvailable: Bool,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let brief = NativeBoardBrief.derive(
            requests: requests,
            events: events,
            eventsAvailable: eventsAvailable)
        let doneCount = requests.filter { $0.status == .done }.count
        var lines = [
            "Mission Control status",
            "\(environmentName) · \(connection.label)",
            needsLine(brief.needsAttentionCount),
            doneLine(doneCount),
        ]

        if brief.runningTasks.isEmpty {
            lines.append("Running now: no running tasks.")
        } else {
            lines.append("Running now:")
            lines.append(contentsOf: brief.runningTasks.map { task in
                "\(NativeHumanCopy.assigneeDisplayName(task.assignee)) is working on “\(task.title)”."
            })
        }

        if eventsAvailable {
            lines.append("Recent finishes from the latest \(brief.loadedEventCount) events loaded:")
            if brief.recentlyFinished.isEmpty {
                lines.append("No finished tasks appear in those loaded events.")
            } else {
                lines.append(contentsOf: brief.recentlyFinished.map {
                    "Finished “\($0.taskTitle)” \(HumanTimeFormatter.label($0.createdAt, relativeTo: now, timeZone: timeZone))."
                })
            }
        } else {
            lines.append("Recent changes aren't available in this view.")
        }
        return lines.joined(separator: "\n")
    }

    private static func needsLine(_ count: Int) -> String {
        count == 1 ? "1 task needs attention." : "\(count) tasks need attention."
    }

    private static func doneLine(_ count: Int) -> String {
        "Done on this board snapshot: \(count)."
    }

}
