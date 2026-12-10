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
        case .triage: return "Triage"
        case .todo: return "To Do"
        case .ready: return "Ready"
        case .running: return "Running"
        case .blocked: return "Blocked"
        case .review: return "Review"
        case .done: return "Done"
        case .archived: return "Archived"
        }
    }

    /// Canonical board column order.
    static let columnOrder: [HermesRequestStatus] = [
        .triage, .todo, .ready, .running, .blocked, .review, .done, .archived,
    ]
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
        case .verified: return "Identity verified"
        case .mismatch: return "Identity mismatch — writes disabled"
        case .unverified: return "Identity as configured on this device"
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
        case .live: return "LIVE"
        case .cached: return "CACHED"
        case .offline: return "OFFLINE"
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
}
