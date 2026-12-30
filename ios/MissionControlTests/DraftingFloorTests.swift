import XCTest
@testable import MissionControl

final class DraftingFloorTests: XCTestCase {
    func testOrchestratorHasItsOwnRoomAndStaysIdleWithoutWork() throws {
        let cards = AgentRoster.makeCards(agents: [], requests: [], isDemo: false)
        let office = LivingOfficeSnapshot.derive(cards: cards, requests: [])
        let floor = DraftingFloorSnapshot.derive(office: office, requests: [])

        let orchestrator = try XCTUnwrap(floor.orchestrator)
        XCTAssertEqual(orchestrator.card.sourceOrRole, "agentic-orchestrator")
        XCTAssertEqual(orchestrator.state, .idle)
        XCTAssertFalse(floor.activeTeams.flatMap(\.occupants).contains {
            $0.id == orchestrator.id
        })
        // The orchestrator (cap) is pulled out of his team's area into
        // his own room, so the Avengers summary counts the other 13.
        let avengers = try XCTUnwrap(floor.teamSummaries.first { $0.team == "Avengers" })
        XCTAssertEqual(avengers.memberCount, 13)
        XCTAssertEqual(avengers.idleCount, 13)
        XCTAssertEqual(avengers.runningCount, 0)
    }

    func testFloorHasNoOrchestratorRoomWhenNoMatchingSourceExists() {
        let cards = AgentRoster.makeCards(agents: [], requests: [], isDemo: false)
            .filter { $0.sourceOrRole != "agentic-orchestrator" }
        let office = LivingOfficeSnapshot.derive(cards: cards, requests: [])

        XCTAssertNil(DraftingFloorSnapshot.derive(office: office, requests: []).orchestrator)
    }

    func testAlsoHereActivesAndArchivedOnlyProfilesAreKeptInTheirHonestAreas() throws {
        let requests = [
            task("unknown-running", assignee: "outside-agent", status: .running),
            task("archived-only", assignee: "thor", status: .archived),
        ]
        let cards = AgentRoster.makeCards(
            agents: [agent("outside-agent", role: "Outside profile")],
            requests: requests,
            isDemo: false)
        let office = LivingOfficeSnapshot.derive(cards: cards, requests: requests)
        let floor = DraftingFloorSnapshot.derive(office: office, requests: requests)

        XCTAssertEqual(floor.alsoHereActive.map(\.card.displayName), ["outside-agent"])
        XCTAssertEqual(floor.orchestrator?.card.callsign, "cap")
        XCTAssertEqual(try XCTUnwrap(office.occupants.first { $0.card.callsign == "thor" }).state, .idle)
        XCTAssertEqual(try XCTUnwrap(floor.standby.first { $0.card.callsign == "thor" }).state, .idle)
    }

    func testExceptionLevelsAndHumanCountSentencesUseOnlyLoadedEvents() {
        let reviewOnly = DraftingFloorException.derive(
            requests: [task("review", assignee: "storm", status: .review)],
            events: [],
            eventsLoaded: false)
        XCTAssertEqual(reviewOnly.level, .attention)
        XCTAssertEqual(reviewOnly.itemCount, 1)
        XCTAssertEqual(reviewOnly.sentence, "1 task is waiting on you.")

        let noExceptions = DraftingFloorException.derive(
            requests: [],
            events: [],
            eventsLoaded: false)
        XCTAssertEqual(noExceptions.level, .calm)
        XCTAssertNil(noExceptions.sentence)

        let failure = event(9, task: "stopped", type: "gave_up", message: "The task stopped.")
        let unloadedFailure = DraftingFloorException.derive(
            requests: [task("stopped", assignee: "storm", status: .todo)],
            events: [failure],
            eventsLoaded: false)
        XCTAssertEqual(unloadedFailure.level, .calm)

        let approvalEvent = event(
            8,
            task: "approval",
            type: "blocked",
            message: "review-required: Confirm the change.")
        let unloadedApproval = DraftingFloorException.derive(
            requests: [task("approval", assignee: "storm", status: .blocked)],
            events: [approvalEvent],
            eventsLoaded: false)
        XCTAssertEqual(unloadedApproval.level, .attention)

        let loadedApproval = DraftingFloorException.derive(
            requests: [task("approval", assignee: "storm", status: .blocked)],
            events: [approvalEvent],
            eventsLoaded: true)
        XCTAssertEqual(loadedApproval.level, .trouble)

        let loadedFailure = DraftingFloorException.derive(
            requests: [task("stopped", assignee: "storm", status: .todo)],
            events: [failure],
            eventsLoaded: true)
        XCTAssertEqual(loadedFailure.level, .trouble)
        XCTAssertEqual(loadedFailure.sentence, "1 task needs your attention.")

        let blockedFailure = DraftingFloorException.derive(
            requests: [task("blocked-failure", assignee: "storm", status: .blocked)],
            events: [event(10, task: "blocked-failure", type: "gave_up", message: "Stopped.")],
            eventsLoaded: true)
        XCTAssertEqual(blockedFailure.level, .trouble)
        XCTAssertEqual(blockedFailure.itemCount, 1)
    }

    func testTriageOrdersDeduplicatesAndDoesNotAlarmOnRecoveredWork() {
        let requests = [
            task("approval", assignee: "storm", status: .blocked),
            task("blocked", assignee: "cap", status: .blocked),
            task("stopped", assignee: "loki", status: .todo),
            task("review", assignee: "fury", status: .review),
            task("recovered", assignee: "spidey", status: .running),
            task("stopped", assignee: "loki", status: .blocked),
        ]
        let events = [
            event(1, task: "approval", type: "blocked", message: "review-required: Confirm the change."),
            event(2, task: "stopped", type: "gave_up", message: "The run stopped."),
            event(3, task: "stopped", type: "worker_lost", message: "A later report."),
            event(4, task: "recovered", type: "gave_up", message: "An earlier run stopped."),
        ]
        let triage = DraftingFloorTriage.derive(
            requests: requests,
            events: events,
            eventsLoaded: true,
            taskDetails: [:])

        XCTAssertEqual(triage.items.map(\.task.id), ["approval", "blocked", "stopped", "review"])
        XCTAssertEqual(triage.items.map(\.kind), [
            .approvalRequired, .blocked, .stoppedUnexpectedly, .review,
        ])
        XCTAssertFalse(triage.items.contains { $0.task.id == "recovered" })
        XCTAssertEqual(triage.items.first?.reason, "Confirm the change.")
        XCTAssertEqual(triage.items[2].event?.eventId, 3)
        XCTAssertNil(triage.items[1].reason)
        XCTAssertNil(triage.items[1].timestampLabel)
        XCTAssertEqual(
            DraftingFloorTriageKind.blocked.actions,
            [.approveAndResume, .comment, .reassign, .open])
        XCTAssertEqual(
            DraftingFloorTriageKind.approvalRequired.actions,
            [.approveAndResume, .comment, .reassign, .open])
        XCTAssertEqual(
            DraftingFloorTriageKind.stoppedUnexpectedly.actions,
            [.open, .comment])
        XCTAssertEqual(DraftingFloorTriageKind.review.actions, [.open, .comment])
        XCTAssertFalse(triage.items.flatMap(\.actions).contains { $0.rawValue == "retry" })
    }

    func testTriageFallsBackToBoardFactsWhenEventsAreNotLoaded() {
        let triage = DraftingFloorTriage.derive(
            requests: [
                task("blocked", assignee: "storm", status: .blocked),
                task("review", assignee: "cap", status: .review),
                task("failed", assignee: "loki", status: .todo),
            ],
            events: [event(1, task: "failed", type: "gave_up", message: "Stopped.")],
            eventsLoaded: false,
            taskDetails: [:])

        XCTAssertEqual(triage.items.map(\.kind), [.blocked, .review])
    }

    func testLinksUseOnlyLoadedDetailAndReportUnresolvedTargets() throws {
        let focused = task("focus", assignee: "storm", status: .running)
        let parent = task("parent", assignee: "cap", status: .done)
        let detail = HermesTaskDetail(
            request: focused,
            parents: ["parent", "missing-parent", "parent"],
            children: ["missing-child"],
            result: nil,
            failureInfo: nil,
            blockReason: nil,
            taskFields: [],
            commentCount: 0,
            runCount: 0)
        let unloaded = DraftingFloorLinks.derive(detail: nil, requests: [focused, parent])
        XCTAssertFalse(unloaded.isLoaded)

        let links = DraftingFloorLinks.derive(
            detail: detail,
            requests: [focused, parent])
        XCTAssertTrue(links.isLoaded)
        XCTAssertEqual(links.parents.count, 2)
        XCTAssertEqual(links.parents.first?.task?.title, "parent")
        XCTAssertNil(links.parents.last?.task)
        XCTAssertEqual(links.children.count, 1)
        XCTAssertNil(links.children[0].task)
        XCTAssertEqual(links.parents[1].unresolvedLabel, "Parent task isn't in the loaded board.")
        XCTAssertEqual(links.children[0].unresolvedLabel, "Child task isn't in the loaded board.")
        XCTAssertEqual(links.parents[0].direction, .parent)
        XCTAssertEqual(links.children[0].direction, .child)
    }

    func testInTrayContainsOnlyUniqueUnassignedActiveTasks() {
        let requests = [
            task("running", assignee: "", status: .running),
            task("running", assignee: "storm", status: .blocked),
            task("queued", assignee: "unassigned", status: .todo),
            task("done", assignee: "", status: .done),
            task("archived", assignee: "", status: .archived),
        ]
        let office = LivingOfficeSnapshot.derive(
            cards: AgentRoster.makeCards(agents: [], requests: requests, isDemo: false),
            requests: requests)
        let floor = DraftingFloorSnapshot.derive(office: office, requests: requests)

        XCTAssertEqual(floor.unassignedTasks.map(\.id), ["running", "queued"])

        let emptyOffice = LivingOfficeSnapshot.derive(cards: [], requests: [])
        XCTAssertTrue(DraftingFloorSnapshot.derive(office: emptyOffice, requests: []).unassignedTasks.isEmpty)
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

    private func agent(_ name: String, role: String) -> HermesAgent {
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

    private func event(
        _ id: Int,
        task: String,
        type: String,
        message: String
    ) -> HermesBoardEvent {
        HermesBoardEvent(
            eventId: id,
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
