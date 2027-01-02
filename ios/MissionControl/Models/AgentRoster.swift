import Foundation

struct AgentRosterProfile: Equatable, Identifiable {
    var callsign: String
    var team: String
    var source: String
    /// The job in two words, for the line under the agent's name.
    var job: String
    var look: PixelCharacterLook

    var id: String { callsign }
}

enum AgentWorkState: Equatable {
    case working
    case noRunningTask
    case noRunsReported

    var label: String {
        switch self {
        case .working: "Working"
        case .noRunningTask: "No task is being worked on"
        case .noRunsReported: "No work sessions reported"
        }
    }
}

struct AgentRosterCard: Equatable, Identifiable {
    var id: String
    var displayName: String
    var callsign: String?
    var team: String?
    var sourceOrRole: String
    var look: PixelCharacterLook
    var activityNames: [String]
    var workState: AgentWorkState
    var currentTaskID: String?
    var runCount: Int?
    var doneCount: Int?
    var failedCount: Int?
    var reportedState: NativeAgentState?
    var recentTask: AgentRecentTask?
    var recentTaskRecord: AgentRecentTaskRecord?
    var idleSince: String?
    var isDemo: Bool

    var reportedStateLabel: String {
        reportedState?.label ?? "Status not reported"
    }

    var recentTaskSummary: String? {
        switch recentTaskRecord {
        case .some(.noTask):
            return "No recent task recorded."
        case .some(.available):
            guard let recentTask else { return "Recent task details unavailable." }
            guard let status = recentTask.status else { return "Recent task status not reported." }
            return "Most recent task: \(status.label)"
        case .some(.unavailable):
            return "Recent task details unavailable."
        case nil:
            return nil
        }
    }

    var activityNote: String? {
        guard !activityNames.isEmpty else { return nil }
        if let callsign, activityNames.count == 1,
           activityNames[0].caseInsensitiveCompare(callsign) == .orderedSame {
            return nil
        }
        return "Activity recorded as \(activityNames.joined(separator: " + "))"
    }
}

struct AgentRequestIndex: Equatable {
    let requests: [HermesRequest]
    let requestsByCanonicalAssignee: [String: [HermesRequest]]
    let runningRequestIDs: Set<String>
    let canonicalAssigneeByRequestID: [String: String]
    let canonicalAssigneesByPosition: [String]

    init(requests: [HermesRequest]) {
        self.requests = requests
        var grouped: [String: [HermesRequest]] = [:]
        var canonicalByID: [String: String] = [:]
        var canonicalByPosition: [String] = []
        var runningIDs = Set<String>()
        for request in requests {
            let canonical = AgentRoster.canonicalAssignee(request.assignee)
            grouped[canonical, default: []].append(request)
            canonicalByPosition.append(canonical)
            if canonicalByID[request.id] == nil {
                canonicalByID[request.id] = canonical
            }
            if request.status == .running {
                runningIDs.insert(request.id)
            }
        }
        requestsByCanonicalAssignee = grouped
        runningRequestIDs = runningIDs
        canonicalAssigneeByRequestID = canonicalByID
        canonicalAssigneesByPosition = canonicalByPosition
    }

    func canonicalAssignee(for request: HermesRequest) -> String {
        canonicalAssigneeByRequestID[request.id]
            ?? AgentRoster.canonicalAssignee(request.assignee)
    }

    func canonicalAssignee(at position: Int) -> String? {
        guard canonicalAssigneesByPosition.indices.contains(position) else { return nil }
        return canonicalAssigneesByPosition[position]
    }

    func requests(matchingCanonicalAssignee target: String) -> [HermesRequest] {
        let matchingKeys = requestsByCanonicalAssignee.keys.filter {
            $0.localizedCaseInsensitiveCompare(target) == .orderedSame
        }
        guard !matchingKeys.isEmpty else { return [] }
        if matchingKeys.count == 1, let exact = requestsByCanonicalAssignee[matchingKeys[0]] {
            return exact
        }
        let matchingKeySet = Set(matchingKeys)
        return requests.enumerated().compactMap { position, request in
            guard let assignee = canonicalAssignee(at: position),
                  matchingKeySet.contains(assignee) else { return nil }
            return request
        }
    }
}

enum AgentRoster {
    // The live fleet, reconciled December 30, 2026 (see
    // docs/delivery/22-agent-map-reconciliation.md): 13 Avengers holding
    // the architecture seats, 6 X-Men — 4 holding the HCW content seats,
    // plus forge and tutor, the two newest fleet profiles — and Captain
    // Marvel, adopted alongside the Avengers. The Watcher is Hermes
    // itself and stands beside the teams.
    static let profiles: [AgentRosterProfile] = [
        profile("cap", team: "Avengers", source: "agentic-orchestrator", job: "Team lead"),
        profile("thor", team: "Avengers", source: "azure-cloud-architect", job: "Azure architect"),
        profile("doctorstrange", team: "Avengers", source: "aws-cloud-architect", job: "AWS architect"),
        profile("vision", team: "Avengers", source: "google-cloud-architect", job: "Google architect"),
        profile("wanda", team: "Avengers", source: "google-cloud-expert-designer", job: "Google designer"),
        profile("panther", team: "Avengers", source: "terraform-expert-engineer", job: "Terraform builder"),
        profile("antman", team: "Avengers", source: "docker-senior-engineer", job: "Container builder"),
        profile("spidey", team: "Avengers", source: "github-expert-engineer", job: "GitHub engineer"),
        profile("ironman", team: "Avengers", source: "python-distinguished-engineer", job: "Python engineer"),
        profile("hulk", team: "Avengers", source: "typescript-distinguished-engineer", job: "TypeScript engineer"),
        profile("hawkeye", team: "Avengers", source: "infrastructure-pr-reviewer", job: "Change reviewer"),
        profile("fury", team: "Avengers", source: "finops-professional-practitioner", job: "Cost analyst"),
        profile("widow", team: "Avengers", source: "cloud-cybersecurity-engineer", job: "Security engineer"),
        profile("xavier", team: "X-Men", source: "strategist", job: "Content planner"),
        profile("beast", team: "X-Men", source: "writer", job: "Article writer"),
        profile("cyclops", team: "X-Men", source: "editor", job: "Content editor"),
        profile("dazzler", team: "X-Men", source: "social", job: "Social writer"),
        profile("forge", team: "X-Men", source: "finops-analyst", job: "FinOps analyst"),
        profile("tutor", team: "X-Men", source: "training-teaching-lead", job: "Training lead"),
        profile("captainmarvel", team: "Avengers", source: "icm-knowledge-architect", job: "Knowledge keeper"),
        // Hermes itself. The board calls it "default"; see `boardName(for:)`.
        profile("watcher", team: "Hermes", source: "main-orchestrator", job: "Main assistant"),
    ]

    /// Every agent on the roster has a robot of its own, under its callsign.
    private static func profile(
        _ callsign: String,
        team: String,
        source: String,
        job: String
    ) -> AgentRosterProfile {
        AgentRosterProfile(
            callsign: callsign,
            team: team,
            source: source,
            job: job,
            look: PixelCharacterLook(robotID: callsign))
    }

    // Historical names resolve to the seat that did the work, as that seat
    // is held today. Live callsigns are matched before this table is ever
    // consulted (see canonicalName(for:)), so the seven callsigns that
    // changed meaning in the December 26, 2026 rename (cap, spidey, fury,
    // xavier, beast, cyclops, dazzler), plus forge, which the FinOps seat
    // took on January 1, 2027, can never be stolen by an alias: they
    // always bind to the live profile, and their retired meanings are
    // reachable only through the retired names below.
    private static let legacyAliases: [String: String] = [
        // Retired callsigns → the live agent holding that seat now.
        "storm": "thor",
        "colossus": "doctorstrange",
        "sage": "vision",
        "magneto": "panther",
        "nightcrawler": "antman",
        "rogue": "spidey",
        "bishop": "fury",
        "psylocke": "widow",
        "loki": "beast",
        // The board's own name for the main profile.
        "default": "watcher",
        // HCW role words → the live agent holding that seat now.
        "strategist": "xavier",
        "writer": "beast",
        "editor": "cyclops",
        "social": "dazzler",
    ]

    private static let sourceAliases = Dictionary(
        uniqueKeysWithValues: profiles.map { ($0.source, $0.callsign) })

    static func makeCards(
        agents: [HermesAgent],
        requests: [HermesRequest],
        isDemo: Bool
    ) -> [AgentRosterCard] {
        makeCards(
            agents: agents,
            requestIndex: AgentRequestIndex(requests: requests),
            isDemo: isDemo)
    }

    static func makeCards(
        agents: [HermesAgent],
        requestIndex: AgentRequestIndex,
        isDemo: Bool
    ) -> [AgentRosterCard] {
        let requests = requestIndex.requests
        if isDemo {
            return agents.map { agent in
                AgentRosterCard(
                    id: "demo:\(agent.name)",
                    displayName: agent.name,
                    callsign: nil,
                    team: nil,
                    sourceOrRole: agent.role,
                    look: fallbackLook(for: agent.name),
                    activityNames: [],
                    workState: workState(for: agent, requests: requests, canonical: nil),
                    currentTaskID: runningTaskID(for: agent, requests: requests, canonical: nil),
                    runCount: agent.runCount,
                    doneCount: agent.doneCount,
                    failedCount: agent.failedCount,
                    reportedState: agent.reportedState,
                    recentTask: agent.recentTask,
                    recentTaskRecord: agent.recentTaskRecord,
                    idleSince: agent.idleSince,
                    isDemo: true)
            }
        }

        let grouped = Dictionary(grouping: agents) { canonicalName(for: $0) ?? "" }
        var cards = profiles.map { profile -> AgentRosterCard in
            let records = grouped[profile.callsign] ?? []
            let reportedState = records.compactMap(\.reportedState).first
            let recentTaskReport = records.first { $0.recentTaskRecord != nil }
            let idleSince = records.first {
                $0.reportedState == .idle && $0.idleSince != nil
            }?.idleSince
            let assignedRequests = requestIndex.requests(matchingCanonicalAssignee: profile.callsign)
            let runningRequest = assignedRequests.first { $0.status == .running }
            let names = Array(Set(records.map(\.name))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            let hasAssignedTasks = !assignedRequests.isEmpty
            let hasReportedRuns = records.contains {
                $0.runCount != nil || $0.doneCount != nil || $0.failedCount != nil
            }
            let state: AgentWorkState = runningRequest != nil
                ? .working
                : (hasAssignedTasks || hasReportedRuns ? .noRunningTask : .noRunsReported)
            return AgentRosterCard(
                id: profile.callsign,
                displayName: profile.callsign,
                callsign: profile.callsign,
                team: profile.team,
                sourceOrRole: profile.source,
                look: profile.look,
                activityNames: names,
                workState: state,
                currentTaskID: runningRequest?.id ?? records.compactMap {
                    guard let taskID = $0.currentRequestId,
                          requestIndex.runningRequestIDs.contains(taskID) else { return nil }
                    return taskID
                }.first,
                runCount: sumReported(records.map(\.runCount)),
                doneCount: sumReported(records.map(\.doneCount)),
                failedCount: sumReported(records.map(\.failedCount)),
                reportedState: reportedState,
                recentTask: recentTaskReport?.recentTask,
                recentTaskRecord: recentTaskReport?.recentTaskRecord,
                idleSince: idleSince,
                isDemo: false)
        }

        let unknownRecords = agents.filter { canonicalName(for: $0) == nil }
        cards.append(contentsOf: unknownRecords.map { agent in
            let runningRequest = runningRequest(for: agent, requests: requests)
            return AgentRosterCard(
                id: "bridge:\(agent.name)",
                displayName: agent.name,
                callsign: nil,
                team: nil,
                sourceOrRole: agent.role,
                look: fallbackLook(for: agent.name),
                activityNames: [agent.name],
                workState: workState(for: agent, requests: requests, canonical: nil),
                currentTaskID: runningRequest?.id,
                runCount: agent.runCount,
                doneCount: agent.doneCount,
                failedCount: agent.failedCount,
                reportedState: agent.reportedState,
                recentTask: agent.recentTask,
                recentTaskRecord: agent.recentTaskRecord,
                idleSince: agent.idleSince,
                isDemo: false)
        })
        return cards
    }

    static func canonicalAssignee(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "unassigned" }
        return canonicalName(for: trimmed) ?? trimmed
    }

    /// The name to send to the board, which starts nothing for a name it
    /// doesn't know.
    static func boardName(for callsign: String) -> String {
        callsign == "watcher" ? "default" : callsign
    }

    static func profile(callsign: String) -> AgentRosterProfile? {
        profiles.first { $0.callsign == callsign }
    }

    /// The two-word job of the roster agent with this source role.
    static func job(forSource source: String) -> String? {
        let name = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return profiles.first { $0.source == name }?.job
    }

    static func look(forAssignee assignee: String) -> PixelCharacterLook {
        profile(callsign: canonicalAssignee(assignee))?.look ?? fallbackLook(for: assignee)
    }

    /// Agents the roster doesn't know share one plain robot. Its color comes
    /// from the name, so an agent keeps its color.
    static func fallbackLook(for rawName: String) -> PixelCharacterLook {
        let tint = Int(stableHash(rawName) % UInt32(RobotArtData.plainCount))
        return PixelCharacterLook(robotID: "plain\(tint)")
    }

    static func stableHash(_ value: String) -> UInt32 {
        value.unicodeScalars.reduce(UInt32.zero) { hash, scalar in
            hash &* 31 &+ UInt32(scalar.value)
        }
    }

    private static func canonicalName(for agent: HermesAgent) -> String? {
        canonicalName(for: agent.name) ?? canonicalName(for: agent.role)
    }

    private static func canonicalName(for rawName: String) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if profiles.contains(where: { $0.callsign == name }) { return name }
        return legacyAliases[name] ?? sourceAliases[name]
    }

    private static func runningTaskID(
        for agent: HermesAgent,
        requests: [HermesRequest],
        canonical: String?
    ) -> String? {
        if let taskID = agent.currentRequestId,
           requests.contains(where: { $0.id == taskID && $0.status == .running }) {
            return taskID
        }
        return requests.first { request in
            guard request.status == .running else { return false }
            if let canonical {
                return canonicalAssignee(request.assignee) == canonical
            }
            return request.assignee.caseInsensitiveCompare(agent.name) == .orderedSame
        }?.id
    }

    private static func runningRequest(for agent: HermesAgent, requests: [HermesRequest]) -> HermesRequest? {
        guard let id = runningTaskID(for: agent, requests: requests, canonical: nil) else { return nil }
        return requests.first { $0.id == id }
    }

    private static func workState(
        for agent: HermesAgent,
        requests: [HermesRequest],
        canonical: String?
    ) -> AgentWorkState {
        if runningTaskID(for: agent, requests: requests, canonical: canonical) != nil {
            return .working
        }
        let hasAssignedTask = requests.contains { request in
            guard request.status != .done && request.status != .archived else { return false }
            if let canonical {
                return canonicalAssignee(request.assignee) == canonical
            }
            return request.assignee.caseInsensitiveCompare(agent.name) == .orderedSame
        }
        return hasAssignedTask || hasReportedRuns(agent) ? .noRunningTask : .noRunsReported
    }

    private static func hasReportedRuns(_ agent: HermesAgent) -> Bool {
        agent.runCount != nil || agent.doneCount != nil || agent.failedCount != nil
    }

    private static func sumReported(_ values: [Int?]) -> Int? {
        guard values.contains(where: { $0 != nil }) else { return nil }
        return values.compactMap { $0 }.reduce(0, +)
    }
}
