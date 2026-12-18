import Foundation

enum InsightWorkGroup: String, CaseIterable, Identifiable {
    case running
    case blocked
    case queued
    case review

    var id: String { rawValue }

    var label: String {
        switch self {
        case .running: "Working"
        case .blocked: "Stuck"
        case .queued: "Ready or waiting"
        case .review: "Waiting for review"
        }
    }

    var sortOrder: Int {
        switch self {
        case .running: 0
        case .blocked: 1
        case .queued: 2
        case .review: 3
        }
    }
}

enum InsightActivityKind: String, Equatable {
    case completed
    case blocked
    case approvalRequired
    case failed

    var label: String {
        switch self {
        case .completed: "Finished"
        case .blocked: "Stuck"
        case .approvalRequired: "Needs your review"
        case .failed: "Work stopped unexpectedly"
        }
    }
}

struct InsightTenantCount: Equatable, Identifiable {
    var tenant: String
    var count: Int

    var id: String { tenant }
}

struct InsightActivity: Equatable, Identifiable {
    var event: HermesBoardEvent
    var kind: InsightActivityKind

    var id: Int { event.eventId }

    var displayLabel: String {
        kind == .failed ? NativeHumanCopy.eventLabel(event.type) : kind.label
    }
}

struct InsightWorkload: Equatable, Identifiable {
    var assignee: String
    var group: InsightWorkGroup
    var count: Int

    var id: String { "\(assignee)|\(group.rawValue)" }
}

struct InsightNeedsAttention: Equatable {
    var blocked: [HermesRequest]
    var review: [HermesRequest]
    var approvalRequired: [HermesRequest]
    var terminalFailures: [HermesBoardEvent]
    var loadedEventCount: Int
}

enum NativeInsights {
    static let activeStatuses: [HermesRequestStatus] = [
        .triage, .todo, .ready, .running, .blocked, .review,
    ]

    static func statusCounts(_ requests: [HermesRequest]) -> [HermesRequestStatus: Int] {
        Dictionary(grouping: requests, by: \.status).mapValues(\.count)
    }

    static func needsAttention(
        requests: [HermesRequest],
        events: [HermesBoardEvent]
    ) -> InsightNeedsAttention {
        var seenRequestIDs = Set<String>()
        let uniqueRequests = requests.filter { seenRequestIDs.insert($0.id).inserted }
        let uniqueEvents = uniqueEventsByID(events)
        let currentByID = Dictionary(
            uniqueRequests.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let blocked = uniqueRequests.filter { $0.status == .blocked }
        let review = uniqueRequests.filter { $0.status == .review }
        let approvalIDs = Set(deriveNotifications(events: uniqueEvents).compactMap { notification -> String? in
            guard notification.notificationClass == .approvalRequired,
                  currentByID[notification.taskId]?.status == .blocked else { return nil }
            return notification.taskId
        })
        let terminalFailures = uniqueEvents.filter { event in
            guard ["gave_up", "worker_lost", "protocol_violation"].contains(event.type),
                  let current = currentByID[event.taskId] else { return false }
            return current.status != .done && current.status != .archived
        }.sorted { $0.eventId > $1.eventId }

        return InsightNeedsAttention(
            blocked: blocked,
            review: review,
            approvalRequired: blocked.filter { approvalIDs.contains($0.id) },
            terminalFailures: terminalFailures,
            loadedEventCount: events.count)
    }

    static func workload(_ requests: [HermesRequest]) -> [InsightWorkload] {
        var counts: [String: Int] = [:]
        for request in requests where request.status != .done && request.status != .archived {
            guard let group = workGroup(for: request.status) else { continue }
            let assignee = AgentRoster.canonicalAssignee(request.assignee)
            counts["\(assignee)|\(group.rawValue)", default: 0] += 1
        }
        return counts.compactMap { key, count in
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let group = InsightWorkGroup(rawValue: parts[1]) else { return nil }
            return InsightWorkload(assignee: parts[0], group: group, count: count)
        }.sorted {
            if $0.assignee != $1.assignee {
                return $0.assignee.localizedCaseInsensitiveCompare($1.assignee) == .orderedAscending
            }
            return $0.group.sortOrder < $1.group.sortOrder
        }
    }

    static func tenantCounts(_ requests: [HermesRequest]) -> [InsightTenantCount] {
        let counts = Dictionary(grouping: requests.filter {
            $0.status != .done && $0.status != .archived
        }, by: \.tenant).mapValues(\.count)
        return counts.map { InsightTenantCount(tenant: $0.key, count: $0.value) }
            .sorted { $0.tenant.localizedCaseInsensitiveCompare($1.tenant) == .orderedAscending }
    }

    static func worthyActivity(_ events: [HermesBoardEvent]) -> [InsightActivity] {
        let uniqueEvents = uniqueEventsByID(events)
        let kindByID = Dictionary(
            deriveNotifications(events: uniqueEvents).compactMap { notification -> (Int, InsightActivityKind)? in
                guard let eventID = Int(notification.id) else { return nil }
                let kind: InsightActivityKind
                switch notification.notificationClass {
                case .completed: kind = .completed
                case .blocked: kind = .blocked
                case .approvalRequired: kind = .approvalRequired
                case .failed: kind = .failed
                }
                return (eventID, kind)
            },
            uniquingKeysWith: { first, _ in first })
        return uniqueEvents.compactMap { event in
            kindByID[event.eventId].map { InsightActivity(event: event, kind: $0) }
        }.sorted { $0.event.eventId > $1.event.eventId }
    }

    private static func uniqueEventsByID(_ events: [HermesBoardEvent]) -> [HermesBoardEvent] {
        let eventsByID = Dictionary(
            events.map { ($0.eventId, $0) },
            uniquingKeysWith: { first, _ in first })
        return eventsByID.values.sorted { $0.eventId < $1.eventId }
    }

    private static func workGroup(for status: HermesRequestStatus) -> InsightWorkGroup? {
        switch status {
        case .running: .running
        case .blocked: .blocked
        case .review: .review
        case .triage, .todo, .ready: .queued
        case .done, .archived: nil
        }
    }
}
