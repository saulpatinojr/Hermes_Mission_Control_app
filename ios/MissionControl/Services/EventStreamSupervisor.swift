import Foundation

enum EventStreamResponseDecision: Equatable {
    case accept
    case resync
    case unsupported
    case unauthorized
    case transient
}

enum EventStreamDirtySurface: Hashable {
    case board
    case events
    case agents
    case outputs
    case taskDetail(String)
}

/// Pure connection and batching decisions used by AppState's live-update loop.
enum EventStreamSupervisor {
    static let batchMessageLimit = 50
    static let batchIntervalNanoseconds: UInt64 = 250_000_000
    static let quietIntervalNanoseconds: UInt64 = 500_000_000
    static let heartbeatDeadlineSeconds: TimeInterval = 45
    static let fallbackIntervalSeconds: TimeInterval = 30
    static let streamProbeIntervalSeconds: TimeInterval = 5 * 60
    static let quietBoardRefreshIntervalSeconds: TimeInterval = 5 * 60
    static let transientFailureLimit = 5

    static func responseDecision(statusCode: Int, contentType: String?) -> EventStreamResponseDecision {
        switch statusCode {
        case 200:
            guard let contentType,
                  let mediaType = contentType.lowercased()
                    .split(separator: ";", maxSplits: 1).first
                    .map({ String($0).trimmingCharacters(in: .whitespacesAndNewlines) }),
                  mediaType == "text/event-stream" else {
                return .transient
            }
            return .accept
        case 401, 403:
            return .unauthorized
        case 404:
            return .unsupported
        case 409:
            return .resync
        default:
            return .transient
        }
    }

    static func shouldApply(sequence: Int64, lastApplied: Int64?) -> Bool {
        guard sequence >= 0 else { return false }
        guard let lastApplied else { return true }
        return sequence > lastApplied
    }

    static func streamIDsMatch(expected: String, received: String) -> Bool {
        expected == received
    }

    static func canStart(
        isEnvironment: Bool,
        tokenPresent: Bool,
        eventsEnabled: Bool,
        appActive: Bool,
        boardLive: Bool,
        healthReceivedThisRefresh: Bool,
        identityMismatch: Bool
    ) -> Bool {
        isEnvironment && tokenPresent && eventsEnabled && appActive && boardLive
            && healthReceivedThisRefresh && !identityMismatch
    }

    static func kindRequiresRefetch(_ kind: String) -> Bool {
        kind != "heartbeat"
    }

    static func dirtySurfaces(
        kind: String,
        eventsEnabled: Bool,
        agentsAlreadyLoaded: Bool,
        outputsEnabledAndLoaded: Bool,
        openTaskID: String?
    ) -> Set<EventStreamDirtySurface> {
        guard kindRequiresRefetch(kind) else { return [] }
        var surfaces: Set<EventStreamDirtySurface> = [.board]
        if eventsEnabled { surfaces.insert(.events) }
        if agentsAlreadyLoaded { surfaces.insert(.agents) }
        if outputsEnabledAndLoaded { surfaces.insert(.outputs) }
        if let openTaskID { surfaces.insert(.taskDetail(openTaskID)) }
        return surfaces
    }

    static func backoffDelay(attempt: Int, randomUnit: Double) -> TimeInterval {
        let boundedAttempt = max(0, min(attempt, 5))
        let ceiling = boundedAttempt == 5 ? 30.0 : Double(1 << boundedAttempt)
        let unit = min(1, max(0, randomUnit))
        return ceiling * unit
    }

    /// What to say while waiting: a normal start connects, and only something
    /// that was interrupted or has failed reconnects.
    static func waitingState(interrupted: Bool) -> EventStreamState {
        interrupted ? .reconnecting : .connecting
    }

    /// A refusal, or an address that cannot be asked, gives the same answer
    /// every time. Everything else may be a computer that is off or starting.
    static func isWorthRetrying(_ error: Error) -> Bool {
        guard let error = error as? BridgeError else { return true }
        switch error {
        case .http(let status, _):
            return status != 401 && status != 403
        case .invalidURL, .invalidRequest:
            return false
        case .malformed, .rejected, .partial:
            return true
        }
    }

    static func isCurrentGeneration(_ captured: Int, current: Int) -> Bool {
        captured == current
    }

    static func shouldEnterFallback(transientFailures: Int) -> Bool {
        transientFailures >= transientFailureLimit
    }

    static func streamIsLive(helloReceived: Bool, activityReceived: Bool) -> Bool {
        helloReceived && activityReceived
    }

    static func livenessDeadlineExceeded(
        lastActivityAt: Date,
        now: Date,
        deadline: TimeInterval = heartbeatDeadlineSeconds
    ) -> Bool {
        now.timeIntervalSince(lastActivityAt) >= deadline
    }
}
