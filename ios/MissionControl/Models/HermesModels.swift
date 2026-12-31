import Foundation

/// Board task statuses, mirroring the web client's `HermesRequestStatus`.
enum HermesRequestStatus: String, Codable, CaseIterable {
    case triage
    case todo
    case ready
    case running
    case blocked
    case review
    case done
    case archived

    var label: String {
        switch self {
        case .triage: return "Needs sorting"
        case .todo: return "Not started"
        case .ready: return "Ready to start"
        case .running: return "Working"
        case .blocked: return "Stuck"
        case .review: return "Waiting for review"
        case .done: return "Done"
        case .archived: return "Put away"
        }
    }

    /// Canonical board column order.
    static let columnOrder: [HermesRequestStatus] = [
        .triage, .todo, .ready, .running, .blocked, .review, .done, .archived,
    ]
}

enum NativeAgentState: String, Codable, Equatable {
    case working
    case blocked
    case idle

    var label: String {
        switch self {
        case .working: "Working"
        case .blocked: "Blocked"
        case .idle: "Idle"
        }
    }
}

enum AgentRecentTaskRecord: String, Codable, Equatable {
    case noTask
    case available
    case unavailable
}

struct AgentRecentTask: Equatable, Codable {
    var id: String
    var status: HermesRequestStatus?
}

/// A board task, mirroring the web client's `HermesRequest` read shape.
/// Increment 1 carries the fields the board list renders; comments, runs,
/// and attachments arrive with the request-detail increment.
struct HermesRequest: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var body: String
    var status: HermesRequestStatus
    var assignee: String
    var tenant: String
    var createdAt: String
}

struct HermesTaskDetail: Codable, Equatable {
    var request: HermesRequest
    var parents: [String]
    var children: [String]
    var result: String?
    var failureInfo: String?
    var blockReason: String?
    var taskFields: [HermesTaskField]
    var commentCount: Int
    var runCount: Int
}

struct HermesTaskField: Codable, Equatable, Identifiable {
    var label: String
    var value: String
    var id: String { label }
}

struct HermesComment: Codable, Equatable, Identifiable {
    var id: String
    var author: String
    var body: String
    var createdAt: String
}

enum HermesRunStatus: String, Codable {
    case queued
    case running
    case succeeded
    case failed
    case cancelled
    case unknown
}

struct HermesRun: Codable, Equatable, Identifiable {
    var id: String
    var requestId: String
    var status: HermesRunStatus
    var profile: String?
    var startedAt: String
    var finishedAt: String?
    var summary: String?
    var error: String?
}

struct HermesTaskEvent: Codable, Equatable, Identifiable {
    var id: String
    var eventId: Int?
    var taskId: String
    var type: String
    var actor: String
    var message: String
    var createdAt: String
    var payloadText: String
}

struct HermesTaskEventPage: Codable, Equatable {
    var events: [HermesTaskEvent]
    var nextBefore: String?
}

struct HermesBoardEvent: Codable, Equatable, Identifiable {
    var eventId: Int
    var id: String { String(eventId) }
    var taskId: String
    var taskTitle: String
    var taskStatus: String
    var type: String
    var actor: String
    var message: String
    var createdAt: String
    var payloadText: String
}

struct HermesBoardEventPage: Codable, Equatable {
    var events: [HermesBoardEvent]
    var nextBefore: String?
}

enum HermesNotificationClass: String, Codable {
    case completed
    case failed
    case blocked
    case approvalRequired = "approval-required"
}

struct HermesNotification: Codable, Equatable, Identifiable {
    var id: String
    var eventId: Int
    var taskId: String
    var taskTitle: String
    var notificationClass: HermesNotificationClass
    var message: String
    var createdAt: String
    var eventType: String?

    var displayLabel: String {
        NativeHumanCopy.notificationLabel(
            eventType: eventType ?? "",
            notificationClass: notificationClass)
    }
}

enum HermesOutputKind: String, Codable {
    case file
    case text
    case log
    case attachment
}

enum HermesOutputStatus: String, Codable {
    case draft
    case ready
}

struct HermesOutput: Codable, Equatable, Identifiable {
    var id: String
    var taskId: String
    var runId: String?
    var title: String
    var producingAgent: String
    var status: HermesOutputStatus
    var kind: HermesOutputKind
    var contentType: String
    var size: Int?
    var createdAt: String
    var available: Bool
}

struct HermesOutputContent: Codable, Equatable {
    var content: String?
    var preview: String?
    var truncated: Bool
    var previewTruncated: Bool
    var metadataOnly: Bool
    var missing: Bool
}

struct HermesOutputPage: Codable, Equatable {
    var outputs: [HermesOutput]
    var nextBefore: String?
}

struct HermesAgent: Codable, Equatable, Identifiable {
    var name: String
    var role: String
    var description: String
    var availability: String
    var currentRequestId: String?
    var runCount: Int?
    var doneCount: Int?
    var failedCount: Int?
    var lastActive: String?
    var reportedState: NativeAgentState? = nil
    var recentTask: AgentRecentTask? = nil
    var recentTaskRecord: AgentRecentTaskRecord? = nil
    var idleSince: String? = nil
    var id: String { name }
}

enum NativeFeedStatus: String, Codable {
    case live
    case cached
    case offline
    case demo
    case capabilityOff
}

struct NativeFeedState: Equatable {
    var status: NativeFeedStatus
    var fetchedAt: String?
    var error: String?
}

struct NativeTaskDetailState: Equatable {
    var request: HermesRequest?
    var detail: HermesTaskDetail?
    var runs: [HermesRun]
    var comments: [HermesComment]
    var events: [HermesTaskEvent]
    var nextBefore: String?
    var outputs: [HermesOutput]
    var agents: [HermesAgent]
    var detailFeed: NativeFeedState
    var runsFeed: NativeFeedState
    var commentsFeed: NativeFeedState
    var eventsFeed: NativeFeedState
    var outputsFeed: NativeFeedState
    var agentsFeed: NativeFeedState
    var isLoading: Bool

    static func empty(request: HermesRequest? = nil, loading: Bool = true) -> NativeTaskDetailState {
        let offline = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
        return NativeTaskDetailState(
            request: request,
            detail: nil,
            runs: [],
            comments: [],
            events: [],
            nextBefore: nil,
            outputs: [],
            agents: [],
            detailFeed: offline,
            runsFeed: offline,
            commentsFeed: offline,
            eventsFeed: offline,
            outputsFeed: offline,
            agentsFeed: offline,
            isLoading: loading)
    }
}

struct NativeTaskDetailCache: Codable {
    var request: HermesRequest?
    var detail: HermesTaskDetail?
    var runs: [HermesRun]
    var comments: [HermesComment]
    var events: [HermesTaskEvent]
    var nextBefore: String?
    var outputs: [HermesOutput]
    var agents: [HermesAgent]
    var fetchedAt: String
}

struct NativeOutputsCache: Codable {
    var outputs: [HermesOutput]
    var nextBefore: String?
    var fetchedAt: String
}

struct NativeEventsCache: Codable {
    var events: [HermesBoardEvent]
    var nextBefore: String?
    var fetchedAt: String
}

struct NativeAgentsCache: Codable {
    var agents: [HermesAgent]
    var fetchedAt: String
}

/// The identity a bridge reports about itself from `GET /api/health`
/// (`environment` object). Absent when the bridge is not configured
/// with an identity.
struct BridgeIdentity: Codable, Equatable {
    var id: String
    var name: String
    var role: String?
}

/// Identity handshake state, mirroring the web client's
/// `HermesEnvironmentIdentityState`.
enum IdentityState: String, Codable {
    /// The bridge reported an identity and it matches the recorded one
    /// (or was recorded on first sight).
    case verified
    /// The bridge reported an identity whose id differs from the one
    /// recorded for this environment. Writes stay disabled.
    case mismatch
    /// No identity has been reported (or none recorded yet to compare).
    case unverified

    var label: String {
        switch self {
        case .verified: return "The agent connection matches the one saved here"
        case .mismatch: return "The agent connection doesn’t match; controls are off"
        case .unverified: return "The connection hasn’t confirmed its identity"
        }
    }
}

/// Port of the web client's `classifyEnvironmentIdentity`:
/// no reported identity → unverified; nothing recorded → verified
/// (first sight records it); ids equal → verified; otherwise mismatch.
func classifyIdentity(recorded: BridgeIdentity?, reported: BridgeIdentity?) -> IdentityState {
    guard let reported else { return .unverified }
    guard let recorded else { return .verified }
    return recorded.id == reported.id ? .verified : .mismatch
}

/// Connection honesty state, mirroring the web client's
/// LIVE / CACHED / OFFLINE board states (plus the Demo axis' simulated).
enum ConnectionState: String {
    case live
    case cached
    case offline
    case simulated

    var label: String {
        switch self {
        case .live: return "Connected"
        case .cached: return "Saved copy"
        case .offline: return "Unavailable"
        case .simulated: return "DEMO"
        }
    }
}

/// The board-level result of one health check (`GET /api/health`).
struct BridgeHealth {
    var ok: Bool
    var statusText: String?
    var taskCounts: [String: Int]
    var identity: BridgeIdentity?
    var checkedAt: Date
    /// The contract version the connection reported, or nil when it reported
    /// none (a connection that predates the version field).
    var protocolVersion: Int? = nil
    /// What the connection can do to a task; empty when it predates the list.
    var taskVerbs: Set<String> = []
}
