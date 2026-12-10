import Foundation

enum NativeReadProbe: String, CaseIterable, Identifiable {
    case identity
    case board
    case agents
    case events
    case outputs

    var id: String { rawValue }

    var label: String {
        switch self {
        case .identity: "Health identity"
        case .board: "Board"
        case .agents: "Agents"
        case .events: "Events"
        case .outputs: "Output listing"
        }
    }
}

enum NativeProbeOutcome: Equatable {
    case passed(String)
    case failed(String)
    case skipped(String)

    var label: String {
        switch self {
        case .passed: "Passed"
        case .failed: "Failed"
        case .skipped: "Not run"
        }
    }

    var detail: String {
        switch self {
        case .passed(let detail), .failed(let detail), .skipped(let detail): detail
        }
    }

    var passed: Bool {
        if case .passed = self { return true }
        return false
    }
}

struct NativeReadProbeResult: Equatable, Identifiable {
    var probe: NativeReadProbe
    var outcome: NativeProbeOutcome

    var id: String { probe.id }
}

struct NativeReadVerificationReport: Equatable {
    var environmentID: String
    var results: [NativeReadProbeResult]

    func outcome(for probe: NativeReadProbe) -> NativeProbeOutcome? {
        results.first { $0.probe == probe }?.outcome
    }

    var outputsAvailable: Bool {
        outcome(for: .outputs)?.passed == true
    }

    var coreReadsPassed: Bool {
        [.identity, .board, .agents, .events].allSatisfy {
            outcome(for: $0)?.passed == true
        }
    }
}

enum NativeCapabilityPosture {
    static func revoke(_ entry: EnvironmentEntry) -> EnvironmentEntry {
        var readOnly = entry
        readOnly.verifiedCapabilities = nil
        return readOnly
    }

    static func verifiedSet(outputsAvailable: Bool) -> HermesCapabilities {
        HermesCapabilities(
            requests: .init(
                read: true,
                create: true,
                comment: true,
                reassign: true,
                block: true,
                unblock: true,
                complete: false,
                archive: true),
            agents: .init(list: true, status: true, activity: true),
            execution: .init(history: true, cancel: false, stop: true, events: true),
            outputs: .init(list: outputsAvailable, preview: outputsAvailable, approve: false),
            push: .init(subscribe: false))
    }

    static func canEnable(
        report: NativeReadVerificationReport,
        identityState: IdentityState,
        connection: ConnectionState,
        tokenPresent: Bool
    ) -> Bool {
        tokenPresent
            && connection == .live
            && identityState == .verified
            && report.coreReadsPassed
    }
}
