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
            task("storm-blocked", assignee: "storm", status: .blocked),
            task("colossus-review", assignee: "colossus", status: .review),
            task("sage-queued", assignee: "sage", status: .ready),
            task("bishop-triage", assignee: "bishop", status: .triage),
            task("forge-done", assignee: "forge", status: .done),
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

        XCTAssertEqual(try occupant("storm", in: office).state, .blocked)
        XCTAssertEqual(try occupant("colossus", in: office).state, .review)
        XCTAssertEqual(try occupant("sage", in: office).state, .queued)
        XCTAssertEqual(try occupant("bishop", in: office).state, .queued)
        XCTAssertEqual(try occupant("bishop", in: office).counts.queued, 1)
        XCTAssertEqual(try occupant("forge", in: office).state, .doneForNow)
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
        XCTAssertEqual(avengers.memberCount, 4)
        XCTAssertEqual(avengers.idleCount, 4)
        XCTAssertEqual(avengers.runningCount, 0)
        XCTAssertEqual(avengers.blockedCount, 0)
    }

    func testPulseDeduplicatesWaitingTasksAndDistinguishesUnloadedFromEmptyFeeds() {
        let requests = [
            task("blocked", assignee: "storm", status: .blocked),
            task("blocked", assignee: "storm", status: .review),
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

        XCTAssertEqual(xMen.memberCount, 13)
        XCTAssertEqual(xMen.idleCount, 13)
        XCTAssertEqual(office.alsoHere.map(\.card.displayName), ["unlisted"])
    }

    func testMotionPolicyAndHumanRoleLabels() {
        XCTAssertTrue(LivingOfficeMotionPolicy.shouldAnimate(state: .running, reduceMotion: false))
        XCTAssertFalse(LivingOfficeMotionPolicy.shouldAnimate(state: .running, reduceMotion: true))
        XCTAssertFalse(LivingOfficeMotionPolicy.shouldAnimate(state: .idle, reduceMotion: false))
        XCTAssertEqual(LivingOfficeCopy.roleLabel("azure-cloud-architect"), "Azure cloud architect")
        XCTAssertEqual(LivingOfficeCopy.roleLabel("aws-cloud-architect"), "AWS cloud architect")
        XCTAssertEqual(LivingOfficeCopy.roleLabel(""), "Role not reported")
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
        status: HermesRequestStatus
    ) -> HermesRequest {
        HermesRequest(
            id: id,
            title: id,
            body: "",
            status: status,
            assignee: assignee,
            tenant: "default",
            createdAt: "")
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
