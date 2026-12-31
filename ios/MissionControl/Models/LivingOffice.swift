import Foundation

enum LivingOfficeState: String, CaseIterable, Identifiable, Equatable {
    case running
    case blocked
    case review
    case queued
    case doneForNow
    case idle

    var id: String { rawValue }

    var label: String {
        switch self {
        case .running: "Working"
        case .blocked: "Stuck — needs a look"
        case .review: "Waiting for review"
        case .queued: "Work lined up"
        case .doneForNow: "Done for now"
        case .idle: "Nothing assigned right now"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .running: "working"
        case .blocked: "stuck and needs a look"
        case .review: "waiting for review"
        case .queued: "work lined up"
        case .doneForNow: "done for now"
        case .idle: "nothing assigned right now"
        }
    }
}

struct LivingOfficeTaskCounts: Equatable {
    var running = 0
    var blocked = 0
    var review = 0
    var queued = 0
    var done = 0

    var activeCount: Int {
        running + blocked + review + queued
    }

    var nonzeroSummary: String {
        var parts: [String] = []
        if running > 0 { parts.append("\(running) working") }
        if blocked > 0 { parts.append("\(blocked) stuck") }
        if review > 0 { parts.append("\(review) waiting for review") }
        if queued > 0 { parts.append("\(queued) ready or waiting") }
        if done > 0 { parts.append("\(done) done") }
        return parts.joined(separator: " · ")
    }

    fileprivate init(tasks: [HermesRequest]) {
        for task in tasks {
            switch task.status {
            case .running: running += 1
            case .blocked: blocked += 1
            case .review: review += 1
            case .triage, .todo, .ready: queued += 1
            case .done: done += 1
            case .archived: break
            }
        }
    }
}

struct LivingOfficeOccupant: Equatable, Identifiable {
    var card: AgentRosterCard
    var state: LivingOfficeState
    var representativeTask: HermesRequest?
    var counts: LivingOfficeTaskCounts

    var id: String { card.id }
    var isAlsoHere: Bool { card.team == nil }
}

struct LivingOfficeTeamSummary: Equatable, Identifiable {
    var team: String
    var memberCount: Int
    var runningCount: Int
    var blockedCount: Int
    var reviewCount: Int
    var queuedCount: Int
    var doneForNowCount: Int
    var idleCount: Int

    var id: String { team }

    var statusSummary: String {
        "Agents: \(runningCount) working, \(blockedCount) stuck, \(reviewCount) waiting for review, "
            + "\(queuedCount) ready or waiting, \(doneForNowCount) done for now, "
            + "\(idleCount) with nothing assigned"
    }
}

struct LivingOfficeSnapshot: Equatable {
    var occupants: [LivingOfficeOccupant]
    var teamSummaries: [LivingOfficeTeamSummary]
    var alsoHere: [LivingOfficeOccupant]
    var unassignedActiveCount: Int

    static func derive(
        cards: [AgentRosterCard],
        requests: [HermesRequest]
    ) -> LivingOfficeSnapshot {
        derive(cards: cards, requestIndex: AgentRequestIndex(requests: requests))
    }

    static func derive(
        cards: [AgentRosterCard],
        requestIndex: AgentRequestIndex
    ) -> LivingOfficeSnapshot {
        let uniqueRequests = uniqueRequestsByID(requestIndex.requests)
        var requestsByAssignee: [String: [HermesRequest]] = [:]
        for request in uniqueRequests {
            requestsByAssignee[requestIndex.canonicalAssignee(for: request), default: []].append(request)
        }
        var seenCardIDs = Set<String>()
        let uniqueCards = cards.filter { seenCardIDs.insert($0.id).inserted }

        let occupants = uniqueCards.map { card -> LivingOfficeOccupant in
            let profileName = card.callsign ?? card.displayName
            let assignee = AgentRoster.canonicalAssignee(profileName)
            let tasks = (requestsByAssignee[assignee] ?? []).filter { $0.status != .archived }
            let counts = LivingOfficeTaskCounts(tasks: tasks)
            let (state, representativeTask) = stateAndTask(for: tasks)
            return LivingOfficeOccupant(
                card: card,
                state: state,
                representativeTask: representativeTask,
                counts: counts)
        }

        var teamNames: [String] = []
        for occupant in occupants {
            guard let team = occupant.card.team, !teamNames.contains(team) else { continue }
            teamNames.append(team)
        }
        let teamSummaries = teamNames.map { team -> LivingOfficeTeamSummary in
            let members = occupants.filter { $0.card.team == team }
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

        let alsoHere = occupants.filter(\.isAlsoHere)
        let unassignedActiveCount = (requestsByAssignee["unassigned"] ?? []).filter {
            isActive($0.status)
        }.count

        return LivingOfficeSnapshot(
            occupants: occupants,
            teamSummaries: teamSummaries,
            alsoHere: alsoHere,
            unassignedActiveCount: unassignedActiveCount)
    }

    private static func uniqueRequestsByID(_ requests: [HermesRequest]) -> [HermesRequest] {
        var seenIDs = Set<String>()
        return requests.filter { seenIDs.insert($0.id).inserted }
    }

    private struct DatedRequest {
        var request: HermesRequest
        var date: Date?
    }

    private static func stateAndTask(
        for tasks: [HermesRequest]
    ) -> (LivingOfficeState, HermesRequest?) {
        let datedTasks = tasks.map { request in
            DatedRequest(
                request: request,
                date: HumanTimeFormatter.date(from: request.createdAt))
        }
        let tiers: [(LivingOfficeState, (HermesRequestStatus) -> Bool, Bool)] = [
            (.running, { $0 == .running }, false),
            (.blocked, { $0 == .blocked }, false),
            (.review, { $0 == .review }, false),
            (.queued, Self.isQueued, false),
            (.doneForNow, { $0 == .done }, true),
        ]
        for (state, matches, newestFirst) in tiers {
            let inTier = datedTasks.filter { matches($0.request.status) }
            if let task = inTier.sorted(by: {
                Self.representativeOrder($0, $1, newestFirst: newestFirst)
            }).first {
                return (state, task.request)
            }
        }
        return (.idle, nil)
    }

    private static func representativeOrder(
        _ left: DatedRequest,
        _ right: DatedRequest,
        newestFirst: Bool
    ) -> Bool {
        let leftDate = left.date
        let rightDate = right.date
        if let leftDate, let rightDate, leftDate != rightDate {
            return newestFirst ? leftDate > rightDate : leftDate < rightDate
        }
        if leftDate != nil && rightDate == nil { return true }
        if leftDate == nil && rightDate != nil { return false }
        return left.request.id.localizedCaseInsensitiveCompare(right.request.id) == .orderedAscending
    }

    private static func isQueued(_ status: HermesRequestStatus) -> Bool {
        status == .triage || status == .todo || status == .ready
    }

    private static func isActive(_ status: HermesRequestStatus) -> Bool {
        status != .done && status != .archived
    }
}

struct LivingOfficePulse: Equatable {
    var runningTasks: [HermesRequest]
    var waitingTasks: [HermesRequest]
    var approvalRequiredTaskIDs: Set<String>
    var unassignedActiveCount: Int
    var activeTaskCount: Int
    var recentActivity: [InsightActivity]
    var recentOutputs: [HermesOutput]
    var eventsLoaded: Bool
    var outputsLoaded: Bool

    var isCurrentWorkQuiet: Bool { activeTaskCount == 0 }

    static func derive(
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        outputs: [HermesOutput],
        eventsLoaded: Bool,
        outputsLoaded: Bool,
        attention: InsightNeedsAttention? = nil,
        requestIndex: AgentRequestIndex? = nil
    ) -> LivingOfficePulse {
        var seenRequestIDs = Set<String>()
        let uniqueRequests = requests.filter { seenRequestIDs.insert($0.id).inserted }
        let sharedAttention = attention ?? NativeInsights.needsAttention(requests: uniqueRequests, events: events)
        let index = requestIndex ?? AgentRequestIndex(requests: requests)
        var seenWaitingIDs = Set<String>()
        let waitingTasks = (sharedAttention.blocked + sharedAttention.review).filter {
            seenWaitingIDs.insert($0.id).inserted
        }
        let approvalRequiredTaskIDs = Set(sharedAttention.approvalRequired.map(\.id))

        return LivingOfficePulse(
            runningTasks: uniqueRequests.filter { $0.status == .running },
            waitingTasks: waitingTasks,
            approvalRequiredTaskIDs: approvalRequiredTaskIDs,
            unassignedActiveCount: uniqueRequests.filter {
                index.canonicalAssignee(for: $0) == "unassigned"
                    && $0.status != .done
                    && $0.status != .archived
            }.count,
            activeTaskCount: uniqueRequests.filter {
                $0.status != .done && $0.status != .archived
            }.count,
            recentActivity: eventsLoaded
                ? Array(NativeInsights.worthyActivity(events).prefix(3))
                : [],
            recentOutputs: outputsLoaded ? Array(latestOutputs(outputs).prefix(3)) : [],
            eventsLoaded: eventsLoaded,
            outputsLoaded: outputsLoaded)
    }

    private static func latestOutputs(_ outputs: [HermesOutput]) -> [HermesOutput] {
        var seenIDs = Set<String>()
        let uniqueOutputs = outputs.filter { seenIDs.insert($0.id).inserted }
        let datedOutputs: [(output: HermesOutput, date: Date?)] = uniqueOutputs.map { output in
            (output: output, date: HumanTimeFormatter.date(from: output.createdAt))
        }
        return datedOutputs.sorted { left, right in
            if let leftDate = left.date, let rightDate = right.date, leftDate != rightDate {
                return leftDate > rightDate
            }
            if left.date != nil && right.date == nil { return true }
            if left.date == nil && right.date != nil { return false }
            return left.output.id.localizedCaseInsensitiveCompare(right.output.id) == .orderedAscending
        }.map(\.output)
    }
}

enum LivingOfficeMotionPolicy {
    static func shouldAnimate(
        state: LivingOfficeState,
        reduceMotion: Bool,
        isDemo: Bool = false
    ) -> Bool {
        state == .running && !reduceMotion && !isDemo
    }
}

enum LivingOfficeCopy {
    /// The job line under an agent's name. Agents on the roster have their
    /// own two words; for the rest, the role they report is shortened.
    static func roleLabel(_ rawRole: String) -> String {
        if let job = AgentRoster.job(forSource: rawRole) { return job }
        let words = rawRole
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .map { String($0).lowercased() }
        guard !words.isEmpty else { return "Role not reported" }
        if words.contains("orchestrator") { return "Coordinator" }
        if words.contains("architect") { return "Architect" }
        if words.contains("designer") { return "Designer" }
        if words.contains("reviewer") { return "Reviewer" }
        if words.contains("engineer") { return "Engineer" }
        if words.contains("practitioner") { return "Specialist" }

        let acronyms = [
            "aws": "AWS",
            "finops": "FinOps",
            "github": "GitHub",
            "pr": "PR",
            "api": "API",
        ]
        let formatted = words.enumerated().map { pair -> String in
            let (index, word) = pair
            if let acronym = acronyms[word] { return acronym }
            return index == 0 ? word.capitalized : word
        }
        return formatted.joined(separator: " ")
    }
}
