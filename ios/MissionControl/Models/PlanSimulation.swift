import Foundation

struct PlanSimulation: Equatable {
    let startingRequests: [HermesRequest]
    let startingEvents: [HermesBoardEvent]
    let eventsLoaded: Bool
    private(set) var requests: [HermesRequest]

    init(
        requests: [HermesRequest],
        events: [HermesBoardEvent] = [],
        eventsLoaded: Bool = false
    ) {
        startingRequests = requests
        startingEvents = eventsLoaded ? events : []
        self.eventsLoaded = eventsLoaded
        self.requests = requests
    }

    mutating func reassign(taskID: String, to assignee: String) {
        update(taskID: taskID) { $0.assignee = assignee }
    }

    mutating func setStatus(taskID: String, to status: HermesRequestStatus) {
        update(taskID: taskID) { $0.status = status }
    }

    mutating func discard() {
        requests = startingRequests
    }

    func workload() -> NativeWorkloadSnapshot {
        NativeWorkloadSnapshot.derive(
            requests: requests,
            events: startingEvents,
            eventsLoaded: eventsLoaded)
    }

    private mutating func update(taskID: String, change: (inout HermesRequest) -> Void) {
        guard let index = requests.firstIndex(where: { $0.id == taskID }) else { return }
        change(&requests[index])
    }
}
