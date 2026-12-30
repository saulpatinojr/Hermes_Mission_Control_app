import Foundation

struct PixelCharacterLook: Equatable {
    var skin: UInt32
    var hair: UInt32?
    var shirt: UInt32
    var secondaryShirt: UInt32?
    var splitOrientation: PixelSplitOrientation
    var glyphRows: [String]
    var glyphColors: [String: UInt32]
    var glyphOutlineColor: UInt32?
    var feature: PixelCharacterFeature
    var featureColor: UInt32?
    var highlightColor: UInt32?
}

enum PixelSplitOrientation: Equatable {
    case vertical
    case horizontal
}

enum PixelCharacterFeature: Equatable {
    case standard
    case helmet
    case whiteStreak
    case visor
    case horns
    case eyepatch
}

struct AgentRosterProfile: Equatable, Identifiable {
    var callsign: String
    var team: String
    var source: String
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
    // the architecture seats, 4 X-Men holding the HCW content seats, and
    // Captain Marvel, adopted alongside the Avengers.
    static let profiles: [AgentRosterProfile] = [
        .init(callsign: "cap", team: "Avengers", source: "agentic-orchestrator",
              look: makeLook(skin: fallbackSkin(for: "cap"), hair: fallbackHair(for: "cap"), shirt: 0x2456a6, feature: .helmet, featureColor: 0x2456a6)),
        .init(callsign: "thor", team: "Avengers", source: "azure-cloud-architect",
              look: makeLook(skin: fallbackSkin(for: "thor"), hair: 0xf2f2f2, shirt: 0x0078d4, glyphRows: [".AAA.", "A...A", "AAAAA", "A...A", "A...A"], glyphColors: ["A": 0xffffff])),
        .init(callsign: "doctorstrange", team: "Avengers", source: "aws-cloud-architect",
              look: makeLook(skin: 0xc0c6ce, hair: fallbackHair(for: "doctorstrange"), shirt: 0x23232a, glyphRows: ["O....O", ".O..O.", "..OO..", "......", "......"], glyphColors: ["O": 0xf4901e])),
        .init(callsign: "vision", team: "Avengers", source: "google-cloud-architect",
              look: makeLook(skin: fallbackSkin(for: "vision"), hair: fallbackHair(for: "vision"), shirt: 0xf4f4f4, glyphRows: ["..yy..", ".ryyb.", "ryyybb", "ryyybb", "......"], glyphColors: ["r": 0xea4335, "y": 0xfbbc05, "b": 0x4285f4], glyphOutlineColor: 0x30343b)),
        .init(callsign: "wanda", team: "Avengers", source: "google-cloud-expert-designer",
              look: makeLook(skin: fallbackSkin(for: "wanda"), hair: 0x7a3030, shirt: 0xa93226)),
        .init(callsign: "panther", team: "Avengers", source: "terraform-expert-engineer",
              look: makeLook(skin: fallbackSkin(for: "panther"), hair: fallbackHair(for: "panther"), shirt: 0x17171c)),
        .init(callsign: "antman", team: "Avengers", source: "docker-senior-engineer",
              look: makeLook(skin: 0x3b5bdb, hair: fallbackHair(for: "antman"), shirt: 0x2496ed, glyphRows: [".WWWW.", "WWWWWW", ".WWWW.", "WWWWWW", "......"], glyphColors: ["W": 0xffffff])),
        .init(callsign: "spidey", team: "Avengers", source: "github-expert-engineer",
              look: makeLook(skin: fallbackSkin(for: "spidey"), hair: fallbackHair(for: "spidey"), shirt: 0xc0392b, secondaryShirt: 0x2471a3, splitOrientation: .horizontal)),
        .init(callsign: "ironman", team: "Avengers", source: "python-distinguished-engineer",
              look: makeLook(skin: fallbackSkin(for: "ironman"), hair: fallbackHair(for: "ironman"), shirt: 0x3776ab, secondaryShirt: 0xffd43b)),
        .init(callsign: "hulk", team: "Avengers", source: "typescript-distinguished-engineer",
              look: makeLook(skin: fallbackSkin(for: "hulk"), hair: fallbackHair(for: "hulk"), shirt: 0x2e7d32)),
        .init(callsign: "hawkeye", team: "Avengers", source: "infrastructure-pr-reviewer",
              look: makeLook(skin: fallbackSkin(for: "hawkeye"), hair: fallbackHair(for: "hawkeye"), shirt: 0x6c3483)),
        .init(callsign: "fury", team: "Avengers", source: "finops-professional-practitioner",
              look: makeLook(skin: fallbackSkin(for: "fury"), hair: fallbackHair(for: "fury"), shirt: 0x2b2b33, feature: .eyepatch, featureColor: 0x101014)),
        .init(callsign: "widow", team: "Avengers", source: "cloud-cybersecurity-engineer",
              look: makeLook(skin: fallbackSkin(for: "widow"), hair: 0x7a3030, shirt: 0x1c1c22)),
        .init(callsign: "xavier", team: "X-Men", source: "strategist",
              look: makeLook(skin: fallbackSkin(for: "xavier"), hair: nil, shirt: 0x1c1c22, glyphRows: ["X...X", ".X.X.", "..X..", ".X.X.", "X...X"], glyphColors: ["X": 0xe8c170])),
        .init(callsign: "beast", team: "X-Men", source: "writer",
              look: makeLook(skin: fallbackSkin(for: "beast"), hair: fallbackHair(for: "beast"), shirt: 0x3178c6, glyphRows: [".WWWW.", "W....W", "W....W", "W....W", ".WWWW."], glyphColors: ["W": 0xffffff])),
        .init(callsign: "cyclops", team: "X-Men", source: "editor",
              look: makeLook(skin: fallbackSkin(for: "cyclops"), hair: fallbackHair(for: "cyclops"), shirt: 0x7a1f1f, feature: .visor, featureColor: 0xd42a2a, highlightColor: 0xff6b5e)),
        .init(callsign: "dazzler", team: "X-Men", source: "social",
              look: makeLook(skin: fallbackSkin(for: "dazzler"), hair: 0xffe066, shirt: 0xf2d38a, glyphRows: ["..SS..", "..SS..", ".SSSS.", "..SS..", "......"], glyphColors: ["S": 0xd97706])),
        .init(callsign: "captainmarvel", team: "Avengers", source: "icm-knowledge-architect",
              look: makeLook(skin: fallbackSkin(for: "captainmarvel"), hair: 0xe8c170, shirt: 0xb03a2e, secondaryShirt: 0xe8c170)),
    ]

    // Historical names resolve to the seat that did the work, as that seat
    // is held today. Live callsigns are matched before this table is ever
    // consulted (see canonicalName(for:)), so the seven callsigns that
    // changed meaning in the December 26, 2026 rename (cap, spidey, fury,
    // xavier, beast, cyclops, dazzler) can never be stolen by an alias:
    // they always bind to the live profile, and their retired meanings are
    // reachable only through the retired names below.
    private static let legacyAliases: [String: String] = [
        // Retired callsigns → the live agent holding that seat now.
        "storm": "thor",
        "colossus": "doctorstrange",
        "sage": "vision",
        "magneto": "panther",
        "nightcrawler": "antman",
        "rogue": "spidey",
        "forge": "ironman",
        "bishop": "fury",
        "psylocke": "widow",
        "loki": "beast",
        // HCW role words → the live agent holding that seat now.
        "strategist": "xavier",
        "writer": "beast",
        "editor": "cyclops",
        "social": "dazzler",
    ]

    private static let sourceAliases = Dictionary(
        uniqueKeysWithValues: profiles.map { ($0.source, $0.callsign) })

    private static let skinPalette: [UInt32] = [0xf0c8a0, 0xc68b59, 0x8d5524, 0xffdbac, 0xe0ac69, 0xa1665e]
    private static let hairPalette: [UInt32] = [0x2b2b2b, 0x5a3825, 0xc9a227, 0x8a8a8a, 0x7a3030, 0x4a6741]
    private static let shirtPalette: [UInt32] = [0x4fa4d8, 0xd84f6f, 0x5fce7a, 0xc9a227, 0x9b6fd8, 0xd87f4f]
    private static let legsColor: UInt32 = 0x2d2d3d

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

    static func profile(callsign: String) -> AgentRosterProfile? {
        profiles.first { $0.callsign == callsign }
    }

    static func fallbackLook(for rawName: String) -> PixelCharacterLook {
        let hash = stableHash(rawName)
        let skin = skinPalette[Int(hash % UInt32(skinPalette.count))]
        let hair = hairPalette[Int((hash / 7) % UInt32(hairPalette.count))]
        let shirt = shirtPalette[Int((hash / 31) % UInt32(shirtPalette.count))]
        return makeLook(skin: skin, hair: hair, shirt: shirt)
    }

    static func stableHash(_ value: String) -> UInt32 {
        value.unicodeScalars.reduce(UInt32.zero) { hash, scalar in
            hash &* 31 &+ UInt32(scalar.value)
        }
    }

    private static func canonicalName(for agent: HermesAgent) -> String? {
        if agent.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "default" {
            return nil
        }
        return canonicalName(for: agent.name) ?? canonicalName(for: agent.role)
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

    private static func fallbackSkin(for name: String) -> UInt32 {
        let hash = stableHash(name)
        return skinPalette[Int(hash % UInt32(skinPalette.count))]
    }

    private static func fallbackHair(for name: String) -> UInt32 {
        let hash = stableHash(name)
        return hairPalette[Int((hash / 7) % UInt32(hairPalette.count))]
    }

    private static func makeLook(
        skin: UInt32,
        hair: UInt32?,
        shirt: UInt32,
        secondaryShirt: UInt32? = nil,
        splitOrientation: PixelSplitOrientation = .vertical,
        glyphRows: [String] = [],
        glyphColors: [String: UInt32] = [:],
        glyphOutlineColor: UInt32? = nil,
        feature: PixelCharacterFeature = .standard,
        featureColor: UInt32? = nil,
        highlightColor: UInt32? = nil
    ) -> PixelCharacterLook {
        PixelCharacterLook(
            skin: skin,
            hair: hair,
            shirt: shirt,
            secondaryShirt: secondaryShirt,
            splitOrientation: splitOrientation,
            glyphRows: glyphRows,
            glyphColors: glyphColors,
            glyphOutlineColor: glyphOutlineColor,
            feature: feature,
            featureColor: featureColor,
            highlightColor: highlightColor)
    }
}
