import XCTest
@testable import MissionControl

final class PlanSimulationTests: XCTestCase {
    func testSimulationChangesDoNotMutateStartingRequests() {
        let starting = [
            request("task-a", status: .ready, assignee: "unassigned")
        ]
        var simulation = PlanSimulation(requests: starting)

        simulation.reassign(taskID: "task-a", to: "profile-a")
        simulation.setStatus(taskID: "task-a", to: .running)

        XCTAssertEqual(starting.first?.assignee, "unassigned")
        XCTAssertEqual(starting.first?.status, .ready)
        XCTAssertEqual(simulation.startingRequests, starting)
        XCTAssertEqual(simulation.requests.first?.assignee, "profile-a")
        XCTAssertEqual(simulation.requests.first?.status, .running)
    }

    func testSimulationCountsUseTheExistingWorkloadRules() {
        let starting = [
            request("task-a", status: .running, assignee: "profile-a"),
            request("task-b", status: .ready, assignee: "unassigned")
        ]
        var simulation = PlanSimulation(requests: starting)
        let before = simulation.workload()
        XCTAssertEqual(before.level, .pilingUp)
        XCTAssertEqual(before.counter(.workingNow)?.count, 1)
        XCTAssertEqual(before.counter(.linedUp)?.count, 1)
        XCTAssertEqual(before.counter(.unassigned)?.count, 1)

        simulation.reassign(taskID: "task-b", to: "profile-a")
        simulation.setStatus(taskID: "task-b", to: .running)
        let after = simulation.workload()

        XCTAssertEqual(after.level, .steady)
        XCTAssertEqual(after.counter(.workingNow)?.count, 2)
        XCTAssertEqual(after.counter(.linedUp)?.count, 0)
        XCTAssertEqual(after.counter(.unassigned)?.count, 0)
        XCTAssertEqual(starting[1].status, .ready)
        XCTAssertEqual(starting[1].assignee, "unassigned")
    }

    func testDiscardRestoresTheStartingCopy() {
        let starting = [
            request("task-a", status: .blocked, assignee: "profile-a")
        ]
        var simulation = PlanSimulation(requests: starting)
        simulation.reassign(taskID: "task-a", to: "profile-b")
        simulation.setStatus(taskID: "task-a", to: .done)

        simulation.discard()

        XCTAssertEqual(simulation.requests, starting)
    }

    private func request(
        _ id: String,
        status: HermesRequestStatus,
        assignee: String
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
}
