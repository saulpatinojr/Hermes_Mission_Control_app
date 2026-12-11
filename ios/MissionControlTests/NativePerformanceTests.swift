import XCTest
import Foundation
@testable import MissionControl

final class NativePerformanceTests: XCTestCase {
    func testRevisionedCacheDerivesOnceUntilItsInputRevisionChanges() {
        var cache = RevisionedModelCache<Int, String>()
        var derivations = 0

        XCTAssertEqual(cache.value(for: 4) {
            derivations += 1
            return "first"
        }, "first")
        for _ in 0..<20 {
            XCTAssertEqual(cache.value(for: 4) {
                derivations += 1
                return "unused"
            }, "first")
        }
        XCTAssertEqual(cache.derivationCount, 1)
        XCTAssertEqual(derivations, 1)

        XCTAssertEqual(cache.value(for: 5) {
            derivations += 1
            return "second"
        }, "second")
        XCTAssertEqual(cache.derivationCount, 2)
        XCTAssertEqual(derivations, 2)
    }

    func testBoardCacheKeyChangesWhenSearchFiltersChange() {
        var cache = RevisionedModelCache<NativeBoardModelCacheKey, Int>()
        let allTasks = NativeBoardModelCacheKey(revision: 3, filters: BoardTaskFilters())
        let searchedTasks = NativeBoardModelCacheKey(
            revision: 3,
            filters: BoardTaskFilters(query: "storm"))

        XCTAssertEqual(cache.value(for: allTasks) { 1 }, 1)
        XCTAssertEqual(cache.value(for: allTasks) { 2 }, 1)
        XCTAssertEqual(cache.value(for: searchedTasks) { 3 }, 3)
        XCTAssertEqual(cache.derivationCount, 2)
    }

    func testOfficeScreenModelMatchesPureDerivationsForLoadedBoardInputs() throws {
        let requests = [
            task("running", .running, "storm", "2026-12-10T11:00:00.250Z"),
            task("blocked", .blocked, "xavier", "2026-12-10T10:00:00Z"),
            task("review", .review, "rogue", "2026-12-10T09:00:00Z"),
            task("queued", .ready, "sage", "2026-12-10T08:00:00Z"),
            task("unassigned", .todo, "", "2026-12-10T07:00:00Z"),
            task("unknown", .running, "outside-agent", "2026-12-10T06:00:00Z"),
            task("finished", .done, "cap", "2026-12-09T10:00:00Z"),
            task("archived", .archived, "colossus", "2026-12-08T10:00:00Z"),
        ]
        let events = [
            event(12, task: "blocked", type: "gave_up"),
            event(11, task: "finished", type: "completed"),
        ]
        let outputs = [
            output("storm-file", task: "running", producer: "storm", createdAt: "2026-12-10T11:10:00Z"),
            output("unknown-file", task: "unknown", producer: "unmapped-agent", createdAt: "2026-12-10T11:00:00Z"),
        ]
        let agents = [
            agent("storm", role: "azure-cloud-architect", currentTaskID: "running"),
            agent("outside-agent", role: "Outside profile", currentTaskID: "unknown"),
        ]
        let roster = AgentRosterScreenModel.derive(
            agents: agents,
            requests: requests,
            isDemo: false)
        let model = NativeOfficeScreenModel.derive(
            roster: roster,
            requests: requests,
            events: events,
            outputs: outputs,
            eventsLoaded: true,
            outputsLoaded: true,
            outputsAllowed: true,
            isDemo: false)

        let expectedAttention = NativeInsights.needsAttention(requests: requests, events: events)
        XCTAssertEqual(
            roster.cards,
            AgentRoster.makeCards(agents: agents, requests: requests, isDemo: false))
        for card in roster.cards {
            XCTAssertEqual(
                roster.recentWork(for: card),
                AgentRecentWork.derive(
                    profileName: card.callsign ?? card.displayName,
                    requests: requests))
        }
        let expectedOffice = LivingOfficeSnapshot.derive(cards: roster.cards, requests: requests)
        XCTAssertEqual(model.needsAttention, expectedAttention)
        XCTAssertEqual(model.office, expectedOffice)
        XCTAssertEqual(
            model.floor,
            DraftingFloorSnapshot.derive(office: expectedOffice, requests: requests))
        XCTAssertEqual(
            model.pulse,
            LivingOfficePulse.derive(
                requests: requests,
                events: events,
                outputs: outputs,
                eventsLoaded: true,
                outputsLoaded: true))
        XCTAssertEqual(
            model.workload,
            NativeWorkloadSnapshot.derive(
                requests: requests,
                events: events,
                eventsLoaded: true))
        XCTAssertEqual(
            model.exception,
            DraftingFloorException.derive(
                requests: requests,
                events: events,
                eventsLoaded: true))
        XCTAssertEqual(
            model.documentPlacement,
            OfficeDocumentPlacement.derive(
                outputs: outputs,
                cards: roster.cards,
                outputsLoaded: true,
                outputsAllowed: true,
                isDemo: false))
        XCTAssertEqual(model.floor.unassignedTasks.map(\.id), ["unassigned"])
        XCTAssertEqual(model.floor.orchestrator?.card.callsign, "xavier")
        XCTAssertEqual(model.exception.level, .trouble)
        XCTAssertEqual(model.documentPlacement.byOccupantID["storm"]?.outputs.map(\.id), ["storm-file"])
        XCTAssertEqual(model.documentPlacement.inTray.map(\.id), ["unknown-file"])

        let magneto = try XCTUnwrap(model.office.occupants.first { $0.card.callsign == "magneto" })
        XCTAssertEqual(magneto.state, .idle)
        XCTAssertTrue(model.office.occupants.contains { $0.card.id == "bridge:outside-agent" })
        XCTAssertEqual(model.untouchedLongest, NativeUntouchedActivity.longest(
            requests: requests,
            events: events,
            eventsLoaded: true))
    }

    func testBoardScreenModelMatchesSearchGroupsAndBrief() {
        let requests = [
            task("storm-running", .running, "storm", "2026-12-10T11:00:00Z"),
            task("cap-blocked", .blocked, "strategist", "2026-12-10T10:00:00Z"),
            task("outside-ready", .ready, "outside-agent", "2026-12-10T09:00:00Z"),
        ]
        let events = [event(8, task: "storm-running", type: "heartbeat")]
        let filters = BoardTaskFilters(query: "storm", team: .xMen, status: .running)
        let model = NativeBoardScreenModel.derive(
            requests: requests,
            events: events,
            eventsAvailable: true,
            filters: filters)

        let filtered = NativeBoardSearch.filter(requests, using: filters)
        let expectedGroups = HermesRequestStatus.columnOrder.compactMap { status -> NativeBoardStatusGroup? in
            let tasks = filtered.filter { $0.status == status }
            return tasks.isEmpty ? nil : NativeBoardStatusGroup(status: status, tasks: tasks)
        }
        XCTAssertEqual(model.filteredRequests, filtered)
        XCTAssertEqual(model.filteredRequests.map(\.id), ["storm-running"])
        XCTAssertEqual(model.groups, expectedGroups)
        XCTAssertEqual(
            model.brief,
            NativeBoardBrief.derive(requests: requests, events: events, eventsAvailable: true))
        XCTAssertEqual(model.agentOptions, NativeBoardSearch.agentOptions(requests))
    }

    func testRecentWorkSortsFractionalAndPlainISOOncePerTask() {
        let tasks = [
            task("fractional-newest", .done, "storm", "2026-12-10T11:00:00.500Z"),
            task("plain-middle", .done, "storm", "2026-12-10T11:00:00Z"),
            task("older", .done, "storm", "2026-12-09T11:00:00Z"),
        ]
        let result = AgentRecentWork.derive(profileName: "storm", requests: tasks)
        XCTAssertEqual(result.recentlyDone.map(\.id), [
            "fractional-newest",
            "plain-middle",
            "older",
        ])
    }

    func testEventStreamStateDoesNotAssignAnUnchangedValue() async {
        await MainActor.run {
            let suiteName = "NativePerformanceTests-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let state = AppState(localFeatureStore: NativeLocalFeatureStore(defaults: defaults))

            _ = state.officeScreenModel()
            state.setEventStreamState(.off)
            XCTAssertEqual(state.eventStreamStateAssignmentCount, 0)
            state.setEventStreamState(.live)
            XCTAssertEqual(state.eventStreamStateAssignmentCount, 1)
            _ = state.officeScreenModel()
            XCTAssertEqual(state.officeScreenDerivationCount, 1)
            state.setEventStreamState(.live)
            XCTAssertEqual(state.eventStreamStateAssignmentCount, 1)
        }
    }

    private func task(
        _ id: String,
        _ status: HermesRequestStatus,
        _ assignee: String,
        _ createdAt: String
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

    private func event(_ id: Int, task: String, type: String) -> HermesBoardEvent {
        HermesBoardEvent(
            eventId: id,
            taskId: task,
            taskTitle: task,
            taskStatus: "",
            type: type,
            actor: "",
            message: "",
            createdAt: "2026-12-10T11:15:00Z",
            payloadText: "")
    }

    private func agent(
        _ name: String,
        role: String,
        currentTaskID: String?
    ) -> HermesAgent {
        HermesAgent(
            name: name,
            role: role,
            description: "",
            availability: "",
            currentRequestId: currentTaskID,
            runCount: 1,
            doneCount: 0,
            failedCount: 0,
            lastActive: nil)
    }

    private func output(
        _ id: String,
        task: String,
        producer: String,
        createdAt: String
    ) -> HermesOutput {
        HermesOutput(
            id: id,
            taskId: task,
            runId: nil,
            title: id,
            producingAgent: producer,
            status: .ready,
            kind: .file,
            contentType: "text/plain",
            size: nil,
            createdAt: createdAt,
            available: true)
    }
}
