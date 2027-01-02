import XCTest
@testable import MissionControl

final class LivingOfficeTests: XCTestCase {
    func testOccupantStatePriorityAndRepresentativeTask() throws {
        let requests = [
            task("running", assignee: "xavier", status: .running),
            task("blocked", assignee: "xavier", status: .blocked),
            task("review", assignee: "xavier", status: .review),
            task("queued", assignee: "xavier", status: .todo),
            task("done", assignee: "xavier", status: .done),
            task("archived", assignee: "xavier", status: .archived),
            task("thor-blocked", assignee: "thor", status: .blocked),
            task("doctorstrange-review", assignee: "doctorstrange", status: .review),
            task("vision-queued", assignee: "vision", status: .ready),
            task("fury-triage", assignee: "fury", status: .triage),
            task("ironman-done", assignee: "ironman", status: .done),
            task("beast-archived", assignee: "beast", status: .archived),
        ]
        let cards = AgentRoster.makeCards(agents: [], requests: requests, isDemo: false)
        let office = LivingOfficeSnapshot.derive(cards: cards, requests: requests)

        let xavier = try XCTUnwrap(office.occupants.first { $0.card.callsign == "xavier" })
        XCTAssertEqual(xavier.state, .running)
        XCTAssertEqual(xavier.representativeTask?.id, "running")
        XCTAssertEqual(xavier.counts.running, 1)
        XCTAssertEqual(xavier.counts.blocked, 1)
        XCTAssertEqual(xavier.counts.review, 1)
        XCTAssertEqual(xavier.counts.queued, 1)
        XCTAssertEqual(xavier.counts.done, 1)

        XCTAssertEqual(try occupant("thor", in: office).state, .blocked)
        XCTAssertEqual(try occupant("doctorstrange", in: office).state, .review)
        XCTAssertEqual(try occupant("vision", in: office).state, .queued)
        XCTAssertEqual(try occupant("fury", in: office).state, .queued)
        XCTAssertEqual(try occupant("fury", in: office).counts.queued, 1)
        XCTAssertEqual(try occupant("ironman", in: office).state, .doneForNow)
        XCTAssertEqual(try occupant("beast", in: office).state, .idle)
        XCTAssertNil(try occupant("beast", in: office).representativeTask)
    }

    func testDuplicateTaskAndCardIDsKeepFirstAndDoNotDoubleCount() throws {
        let requests = [
            task("shared", assignee: "custom-runner", status: .running),
            task("shared", assignee: "custom-runner", status: .blocked),
        ]
        let agent = bridgeAgent("custom-runner", role: "Custom agent")
        let cards = AgentRoster.makeCards(agents: [agent], requests: requests, isDemo: false)
        let unknownCard = try XCTUnwrap(cards.first { $0.id == "bridge:custom-runner" })
        let office = LivingOfficeSnapshot.derive(
            cards: cards + [unknownCard],
            requests: requests)
        let occupant = try XCTUnwrap(office.occupants.first { $0.id == unknownCard.id })

        XCTAssertEqual(office.occupants.filter { $0.id == unknownCard.id }.count, 1)
        XCTAssertEqual(occupant.state, .running)
        XCTAssertEqual(occupant.counts.running, 1)
        XCTAssertEqual(occupant.counts.blocked, 0)
        XCTAssertTrue(office.alsoHere.contains { $0.id == unknownCard.id })
        XCTAssertNil(occupant.card.team)
        XCTAssertEqual(occupant.card.look, AgentRoster.fallbackLook(for: "custom-runner"))
    }

    func testArchivedOnlyWorkIsIdleAndUnassignedTasksAreCountedHonestly() throws {
        let requests = [
            task("archive-only", assignee: "xavier", status: .archived),
            task("unassigned-running", assignee: "", status: .running),
            task("unassigned-blocked", assignee: "unassigned", status: .blocked),
            task("unassigned-done", assignee: "", status: .done),
            task("unassigned-archived", assignee: "", status: .archived),
        ]
        let cards = AgentRoster.makeCards(agents: [], requests: requests, isDemo: false)
        let office = LivingOfficeSnapshot.derive(cards: cards, requests: requests)

        XCTAssertEqual(try occupant("xavier", in: office).state, .idle)
        XCTAssertEqual(office.unassignedActiveCount, 2)
        let avengers = try XCTUnwrap(office.teamSummaries.first { $0.team == "Avengers" })
        XCTAssertEqual(avengers.memberCount, 14)
        XCTAssertEqual(avengers.idleCount, 14)
        XCTAssertEqual(avengers.runningCount, 0)
        XCTAssertEqual(avengers.blockedCount, 0)
    }

    func testPulseDeduplicatesWaitingTasksAndDistinguishesUnloadedFromEmptyFeeds() {
        let requests = [
            task("blocked", assignee: "thor", status: .blocked),
            task("blocked", assignee: "thor", status: .review),
            task("review", assignee: "cap", status: .review),
            task("unassigned", assignee: "", status: .todo),
        ]
        let events = [
            boardEvent(1, task: "blocked", type: "blocked", message: "review-required: check"),
        ]
        let unloaded = LivingOfficePulse.derive(
            requests: requests,
            events: [],
            outputs: [],
            eventsLoaded: false,
            outputsLoaded: false)
        XCTAssertFalse(unloaded.eventsLoaded)
        XCTAssertFalse(unloaded.outputsLoaded)
        XCTAssertTrue(unloaded.recentActivity.isEmpty)
        XCTAssertTrue(unloaded.recentOutputs.isEmpty)

        let loadedEmpty = LivingOfficePulse.derive(
            requests: requests,
            events: [],
            outputs: [],
            eventsLoaded: true,
            outputsLoaded: true)
        XCTAssertTrue(loadedEmpty.eventsLoaded)
        XCTAssertTrue(loadedEmpty.outputsLoaded)
        XCTAssertTrue(loadedEmpty.recentActivity.isEmpty)
        XCTAssertTrue(loadedEmpty.recentOutputs.isEmpty)

        let pulse = LivingOfficePulse.derive(
            requests: requests,
            events: events,
            outputs: [],
            eventsLoaded: true,
            outputsLoaded: false)
        XCTAssertEqual(pulse.waitingTasks.map(\.id), ["blocked", "review"])
        XCTAssertEqual(pulse.approvalRequiredTaskIDs, ["blocked"])
        XCTAssertEqual(pulse.unassignedActiveCount, 1)
    }

    func testTeamAreaIncludesRosteredIdleMembersAndUnknownAgentsStaySeparate() throws {
        let cards = AgentRoster.makeCards(
            agents: [bridgeAgent("unlisted", role: "Outside profile")],
            requests: [],
            isDemo: false)
        let office = LivingOfficeSnapshot.derive(cards: cards, requests: [])
        let xMen = try XCTUnwrap(office.teamSummaries.first { $0.team == "X-Men" })

        XCTAssertEqual(xMen.memberCount, 6)
        XCTAssertEqual(xMen.idleCount, 6)
        XCTAssertEqual(office.alsoHere.map(\.card.displayName), ["unlisted"])
    }

    func testMotionPolicyAndHumanRoleLabels() {
        XCTAssertTrue(LivingOfficeMotionPolicy.shouldAnimate(state: .running, reduceMotion: false))
        XCTAssertFalse(LivingOfficeMotionPolicy.shouldAnimate(state: .running, reduceMotion: true))
        XCTAssertFalse(LivingOfficeMotionPolicy.shouldAnimate(state: .idle, reduceMotion: false))
        XCTAssertFalse(LivingOfficeMotionPolicy.shouldAnimate(
            state: .running,
            reduceMotion: false,
            isDemo: true))
        XCTAssertEqual(LivingOfficeCopy.roleLabel("azure-cloud-architect"), "Azure architect")
        XCTAssertEqual(LivingOfficeCopy.roleLabel("aws-cloud-architect"), "AWS architect")
        XCTAssertEqual(LivingOfficeCopy.roleLabel("oracle-cloud-architect"), "Architect")
        XCTAssertEqual(LivingOfficeCopy.roleLabel(""), "Role not reported")
    }

    func testRepresentativeTaskDoesNotChangeWhenBoardOrderChanges() throws {
        let requests = [
            task("thor-later", assignee: "thor", status: .running, createdAt: "2025-01-01T12:00:00Z"),
            task("thor-earlier", assignee: "thor", status: .running, createdAt: "2025-01-01T10:00:00Z"),
            task("cap-blocked", assignee: "cap", status: .blocked, createdAt: "2025-01-01T09:00:00Z"),
        ]
        let cards = AgentRoster.makeCards(agents: [], requests: requests, isDemo: false)
        let forward = LivingOfficeSnapshot.derive(cards: cards, requests: requests)
        let reversed = LivingOfficeSnapshot.derive(cards: cards, requests: Array(requests.reversed()))

        let forwardTasks = Dictionary(
            forward.occupants.map { ($0.id, $0.representativeTask?.id) },
            uniquingKeysWith: { first, _ in first })
        let reversedTasks = Dictionary(
            reversed.occupants.map { ($0.id, $0.representativeTask?.id) },
            uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(forwardTasks, reversedTasks)
        XCTAssertEqual(try occupant("thor", in: forward).representativeTask?.id, "thor-earlier")
    }

    func testRunningRepresentativeIsOldestRegardlessOfRequestOrder() throws {
        let newer = task("newer", assignee: "thor", status: .running, createdAt: "2025-01-01T12:00:00Z")
        let older = task("older", assignee: "thor", status: .running, createdAt: "2025-01-01T10:00:00Z")
        for requests in [[newer, older], [older, newer]] {
            let cards = AgentRoster.makeCards(agents: [], requests: requests, isDemo: false)
            let office = LivingOfficeSnapshot.derive(cards: cards, requests: requests)
            XCTAssertEqual(try occupant("thor", in: office).representativeTask?.id, "older")
        }
    }

    func testDoneRepresentativeIsNewestCreatedTask() throws {
        let older = task("older", assignee: "thor", status: .done, createdAt: "2025-01-01T10:00:00Z")
        let newer = task("newer", assignee: "thor", status: .done, createdAt: "2025-01-01T12:00:00Z")
        let cards = AgentRoster.makeCards(agents: [], requests: [older, newer], isDemo: false)
        let office = LivingOfficeSnapshot.derive(cards: cards, requests: [older, newer])

        XCTAssertEqual(try occupant("thor", in: office).representativeTask?.id, "newer")
    }

    func testRepresentativeTiesUseIDAndUnparseableDatesSortLast() throws {
        let tasks = [
            task("z-equal", assignee: "thor", status: .running, createdAt: "2025-01-01T10:00:00Z"),
            task("a-equal", assignee: "thor", status: .running, createdAt: "2025-01-01T10:00:00Z"),
            task("0-invalid", assignee: "thor", status: .running, createdAt: "not-a-date"),
        ]
        let cards = AgentRoster.makeCards(agents: [], requests: tasks, isDemo: false)
        let office = LivingOfficeSnapshot.derive(cards: cards, requests: tasks)
        XCTAssertEqual(try occupant("thor", in: office).representativeTask?.id, "a-equal")

        let invalidOnly = [
            task("z-invalid", assignee: "thor", status: .running, createdAt: "bad"),
            task("a-invalid", assignee: "thor", status: .running, createdAt: "also-bad"),
        ]
        let invalidCards = AgentRoster.makeCards(agents: [], requests: invalidOnly, isDemo: false)
        let invalidOffice = LivingOfficeSnapshot.derive(cards: invalidCards, requests: invalidOnly)
        XCTAssertEqual(try occupant("thor", in: invalidOffice).representativeTask?.id, "a-invalid")
    }

    private func occupant(
        _ callsign: String,
        in office: LivingOfficeSnapshot,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> LivingOfficeOccupant {
        try XCTUnwrap(
            office.occupants.first { $0.card.callsign == callsign },
            "Missing \(callsign)",
            file: file,
            line: line)
    }

    private func task(
        _ id: String,
        assignee: String,
        status: HermesRequestStatus,
        createdAt: String = ""
    ) -> HermesRequest {
        HermesRequest(
            id: id,
            title: id,
            body: "",
            status: status,
            assignee: assignee,
            tenant: "default",
            createdAt: createdAt)
    }

    private func bridgeAgent(_ name: String, role: String) -> HermesAgent {
        HermesAgent(
            name: name,
            role: role,
            description: "",
            availability: "",
            currentRequestId: nil,
            runCount: nil,
            doneCount: nil,
            failedCount: nil,
            lastActive: nil)
    }

    private func boardEvent(
        _ eventID: Int,
        task: String,
        type: String,
        message: String
    ) -> HermesBoardEvent {
        HermesBoardEvent(
            eventId: eventID,
            taskId: task,
            taskTitle: task,
            taskStatus: "",
            type: type,
            actor: "",
            message: message,
            createdAt: "",
            payloadText: "")
    }
}
