import Foundation

/// Actions the native client can actually perform through the bridge.
/// There is intentionally no cancel or complete action.
enum NativeWriteAction: CaseIterable {
    case create
    case comment
    case hold
    case approveAndResume
    case reassign
    case withdraw
    case stop

    var label: String {
        switch self {
        case .create: return "Create task"
        case .comment: return "Add note"
        case .hold: return "Mark stuck"
        case .approveAndResume: return "Approve and continue"
        case .reassign: return "Change assignee"
        case .withdraw: return "Put away"
        case .stop: return "Stop work"
        }
    }
}

/// Capability flags, mirroring the web client's `HermesCapabilities`.
/// The native app never enables a capability the bridge contract does
/// not offer, and — per environment — never more than the environment's
/// own verified set. New environments start in read posture.
struct HermesCapabilities: Codable, Equatable {
    struct Requests: Codable, Equatable {
        var read: Bool
        var create: Bool
        var comment: Bool
        var reassign: Bool
        var block: Bool
        var unblock: Bool
        var complete: Bool
        var archive: Bool
    }

    struct Agents: Codable, Equatable {
        var list: Bool
        var status: Bool
        var activity: Bool
    }

    struct Execution: Codable, Equatable {
        var history: Bool
        var cancel: Bool
        var stop: Bool
        var events: Bool
    }

    struct Outputs: Codable, Equatable {
        var list: Bool
        var preview: Bool
        var approve: Bool
    }

    struct Push: Codable, Equatable {
        var subscribe: Bool
    }

    var requests: Requests
    var agents: Agents
    var execution: Execution
    var outputs: Outputs
    var push: Push

    /// What the bridge contract offers at its fullest (the web client's
    /// module-level Desktop baseline). `complete` and `cancel` have no
    /// bridge verb and stay false; `outputs.approve` has no mechanism
    /// and stays false.
    static let contractBaseline = HermesCapabilities(
        requests: Requests(read: true, create: true, comment: true, reassign: true,
                           block: true, unblock: true, complete: false, archive: true),
        agents: Agents(list: true, status: true, activity: true),
        execution: Execution(history: true, cancel: false, stop: true, events: true),
        outputs: Outputs(list: true, preview: true, approve: false),
        push: Push(subscribe: true)
    )

    /// Effective capabilities for one environment, a port of the web
    /// client's `capabilitiesForEnvironment`:
    /// - effective = contract baseline ∩ the environment's verified set;
    /// - no verified set → read posture (reads, agents, run history and
    ///   events only; no writes, no outputs, no push);
    /// - unverified or mismatched identity forces writes, outputs, and
    ///   push off while reads continue.
    static func effective(verified: HermesCapabilities?, identityState: IdentityState) -> HermesCapabilities {
        let baseline = contractBaseline
        var result: HermesCapabilities
        if let verified {
            result = HermesCapabilities(
                requests: Requests(
                    read: baseline.requests.read && verified.requests.read,
                    create: baseline.requests.create && verified.requests.create,
                    comment: baseline.requests.comment && verified.requests.comment,
                    reassign: baseline.requests.reassign && verified.requests.reassign,
                    block: baseline.requests.block && verified.requests.block,
                    unblock: baseline.requests.unblock && verified.requests.unblock,
                    complete: baseline.requests.complete && verified.requests.complete,
                    archive: baseline.requests.archive && verified.requests.archive),
                agents: Agents(
                    list: baseline.agents.list && verified.agents.list,
                    status: baseline.agents.status && verified.agents.status,
                    activity: baseline.agents.activity && verified.agents.activity),
                execution: Execution(
                    history: baseline.execution.history && verified.execution.history,
                    cancel: baseline.execution.cancel && verified.execution.cancel,
                    stop: baseline.execution.stop && verified.execution.stop,
                    events: baseline.execution.events && verified.execution.events),
                outputs: Outputs(
                    list: baseline.outputs.list && verified.outputs.list,
                    preview: baseline.outputs.preview && verified.outputs.preview,
                    approve: baseline.outputs.approve && verified.outputs.approve),
                push: Push(subscribe: baseline.push.subscribe && verified.push.subscribe)
            )
        } else {
            result = HermesCapabilities(
                requests: Requests(read: baseline.requests.read, create: false, comment: false,
                                   reassign: false, block: false, unblock: false,
                                   complete: false, archive: false),
                agents: baseline.agents,
                execution: Execution(history: baseline.execution.history, cancel: false,
                                     stop: false, events: baseline.execution.events),
                outputs: Outputs(list: false, preview: false, approve: false),
                push: Push(subscribe: false)
            )
        }
        if identityState != .verified {
            result.requests.create = false
            result.requests.comment = false
            result.requests.reassign = false
            result.requests.block = false
            result.requests.unblock = false
            result.requests.archive = false
            result.execution.stop = false
            result.outputs.list = false
            result.outputs.preview = false
            result.push.subscribe = false
        }
        return result
    }

    /// Narrows an environment's capabilities to what the computer
    /// approved for this device. An original connection (no level) is
    /// unchanged. Notifications stay off for an approved device
    /// because the bridge's notification routes accept only original
    /// connections. Viewing-only removes every change, whatever any
    /// verified set says; approval for changes grants nothing by
    /// itself, so the existing per-environment checking and explicit
    /// enablement still decide what turns on.
    static func applyingPairedAccess(
        _ level: PairedAccessLevel?,
        to capabilities: HermesCapabilities
    ) -> HermesCapabilities {
        guard let level else { return capabilities }
        var result = capabilities
        result.push.subscribe = false
        if level == .read {
            result.requests.create = false
            result.requests.comment = false
            result.requests.reassign = false
            result.requests.block = false
            result.requests.unblock = false
            result.requests.complete = false
            result.requests.archive = false
            result.execution.cancel = false
            result.execution.stop = false
            result.outputs.approve = false
        }
        return result
    }

    func allows(_ action: NativeWriteAction) -> Bool {
        switch action {
        case .create: return requests.create
        case .comment: return requests.comment
        case .hold: return requests.block
        case .approveAndResume: return requests.comment && requests.unblock
        case .reassign: return requests.reassign
        case .withdraw: return requests.archive
        case .stop: return execution.stop
        }
    }
}

/// Defense-in-depth gate used by both the UI and AppState before a POST.
/// Capabilities alone are insufficient: the selected source must be a
/// live environment with a verified bridge identity.
enum NativeWriteGate {
    static func allows(
        _ action: NativeWriteAction,
        source: DataSource,
        connection: ConnectionState,
        identityState: IdentityState,
        capabilities: HermesCapabilities
    ) -> Bool {
        guard case .environment(_) = source,
              connection == .live,
              identityState == .verified else {
            return false
        }
        return capabilities.allows(action)
    }
}
