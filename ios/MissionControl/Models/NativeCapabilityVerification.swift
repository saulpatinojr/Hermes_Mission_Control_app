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
        case .identity: "Agent connection identity"
        case .board: "Work board"
        case .agents: "Agent list"
        case .events: "Recent activity"
        case .outputs: "Document list"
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

    var eventsAvailable: Bool {
        outcome(for: .events)?.passed == true
    }

    var coreReadsPassed: Bool {
        [.identity, .board, .agents].allSatisfy {
            outcome(for: $0)?.passed == true
        }
    }
}

enum NativeCapabilityPosture {
    static func canStartVerification(
        source: DataSource,
        connection: ConnectionState,
        identityState: IdentityState,
        storedIdentityMatches: Bool,
        tokenPresent: Bool
    ) -> Bool {
        guard case .environment(_) = source else { return false }
        return connection == .live
            && identityState == .verified
            && storedIdentityMatches
            && tokenPresent
    }

    static func canEnable(
        report: NativeReadVerificationReport,
        source: DataSource,
        identityState: IdentityState,
        connection: ConnectionState,
        storedIdentityMatches: Bool,
        tokenPresent: Bool
    ) -> Bool {
        canStartVerification(
            source: source,
            connection: connection,
            identityState: identityState,
            storedIdentityMatches: storedIdentityMatches,
            tokenPresent: tokenPresent)
            && report.coreReadsPassed
            && source == .environment(id: report.environmentID)
    }

    static func enable(
        _ entry: EnvironmentEntry,
        report: NativeReadVerificationReport,
        verifiedAt: String
    ) -> EnvironmentEntry {
        guard entry.id == report.environmentID, report.coreReadsPassed else { return entry }
        var enabled = entry
        enabled.verifiedCapabilities = EnvironmentEntry.VerifiedCapabilities(
            flags: verifiedSet(
                eventsAvailable: report.eventsAvailable,
                outputsAvailable: report.outputsAvailable),
            verifiedAt: verifiedAt)
        return enabled
    }

    static func revoke(_ entry: EnvironmentEntry) -> EnvironmentEntry {
        var readOnly = entry
        readOnly.verifiedCapabilities = nil
        return readOnly
    }

    static func verifiedSet(eventsAvailable: Bool, outputsAvailable: Bool) -> HermesCapabilities {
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
            execution: .init(history: true, cancel: false, stop: true, events: eventsAvailable),
            outputs: .init(list: outputsAvailable, preview: outputsAvailable, approve: false),
            push: .init(subscribe: false))
    }

}
