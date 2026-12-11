import Foundation

enum RecordedActivitySupport: Equatable {
    case unchecked
    case available
    case unsupported
}

enum RecordedActivityLoadState: Equatable {
    case idle
    case loading
    case loaded
    case unavailable
    case unauthorized
    case unsupported
    case failed
}

enum RecordedActivityFailure: Equatable {
    case historyExpired
    case unsupported
    case unauthorized
    case transient

    static func classify(statusCode: Int) -> RecordedActivityFailure {
        switch statusCode {
        case 404: .unsupported
        case 409: .historyExpired
        case 401, 403: .unauthorized
        default: .transient
        }
    }
}

struct SpineEventsPage: Equatable {
    var streamId: String
    var oldestSeq: Int64
    var headSeq: Int64
    var buffer: Int
    var events: [EventStreamRecord]
    var nextAfter: Int64
    var hasMore: Bool
}

struct RecordedActivityMoment: Equatable, Identifiable {
    var record: EventStreamRecord

    var id: Int64 { record.seq }

    var label: String {
        guard let notificationClass = Self.notificationClass(for: record) else {
            return NativeHumanCopy.eventLabel(record.kind)
        }
        return NativeHumanCopy.notificationLabel(
            eventType: record.kind,
            notificationClass: notificationClass)
    }

    var taskTitle: String {
        record.task?.title ?? "Task details weren't included."
    }

    var timeLabel: String {
        guard let date = HumanTimeFormatter.date(from: String(record.createdAt)) else {
            return "Time not reported"
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    var isWorthy: Bool {
        Self.notificationClass(for: record) != nil
    }

    static func notificationClass(for record: EventStreamRecord) -> HermesNotificationClass? {
        switch record.kind {
        case "completed":
            .completed
        case "blocked":
            isReviewRequired(record.payload) ? .approvalRequired : .blocked
        case "gave_up", "worker_lost", "protocol_violation":
            .failed
        default:
            nil
        }
    }

    private static func isReviewRequired(_ payload: EventStreamPayload?) -> Bool {
        guard let payload else { return false }
        let text: String
        switch payload {
        case .json(let value), .rawText(let value):
            text = value
        }
        return text.range(
            of: "review-required:\\s*",
            options: [.regularExpression, .caseInsensitive]) != nil
    }
}

struct RecordedTaskObservation: Equatable, Identifiable {
    var id: String
    var title: String?
    var status: String?
    var assignee: String?
    var sequence: Int64

    var statusLabel: String? {
        guard let status else { return nil }
        if let knownStatus = HermesRequestStatus(rawValue: status) {
            return knownStatus.label
        }
        return status.replacingOccurrences(of: "_", with: " ").capitalized
    }

    var assigneeLabel: String? {
        assignee.map { NativeHumanCopy.assigneeDisplayName($0) }
    }
}

struct RecordedActivityWindow: Equatable {
    var streamId: String
    var records: [EventStreamRecord]

    var events: [EventStreamRecord] {
        records.filter { $0.kind != "heartbeat" }
    }

    static func derive(events: [EventStreamRecord], streamId: String) -> RecordedActivityWindow {
        RecordedActivityWindow(
            streamId: streamId,
            records: events.sorted { $0.seq < $1.seq })
    }

    var moments: [RecordedActivityMoment] {
        events.map { RecordedActivityMoment(record: $0) }
    }

    var worthyMoments: [RecordedActivityMoment] {
        moments.filter(\.isWorthy)
    }

    var firstSequence: Int64? { records.first?.seq }
    var lastSequence: Int64? { records.last?.seq }

    func fraction(for sequence: Int64) -> Double {
        guard let firstSequence, let lastSequence,
              lastSequence > firstSequence else { return 0 }
        let bounded = min(lastSequence, max(firstSequence, sequence))
        let fraction = Double(bounded - firstSequence) / Double(lastSequence - firstSequence)
        return fraction == 0 ? 0 : min(1, fraction.nextUp)
    }

    func sequence(at fraction: Double) -> Int64? {
        guard let firstSequence, let lastSequence else { return nil }
        guard lastSequence > firstSequence else { return firstSequence }
        let bounded = min(1, max(0, fraction))
        if bounded <= 0 { return firstSequence }
        if bounded >= 1 { return lastSequence }
        let value = Double(firstSequence)
            + Double(lastSequence - firstSequence) * bounded
        guard value < Double(Int64.max) else { return lastSequence }
        return max(firstSequence, Int64(value.rounded(.down)))
    }

    func moment(at fraction: Double) -> RecordedActivityMoment? {
        guard let sequence = sequence(at: fraction),
              let record = events.last(where: { $0.seq <= sequence }) else { return nil }
        return RecordedActivityMoment(record: record)
    }

    func lastRecordedTasks(at fraction: Double) -> [RecordedTaskObservation] {
        guard let sequence = sequence(at: fraction) else { return [] }
        var latestByTaskID: [String: RecordedTaskObservation] = [:]
        for record in records where record.seq <= sequence {
            guard let task = record.task,
                  let id = task.id ?? record.taskId else { continue }
            latestByTaskID[id] = RecordedTaskObservation(
                id: id,
                title: task.title,
                status: task.status,
                assignee: task.assignee,
                sequence: record.seq)
        }
        return latestByTaskID.values.sorted {
            ($0.title ?? "").localizedCaseInsensitiveCompare($1.title ?? "") == .orderedAscending
        }
    }
}
