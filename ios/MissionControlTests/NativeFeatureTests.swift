import XCTest
@testable import MissionControl

final class NativeFeatureTests: XCTestCase {
    func testAppearancePreferencePersistsAndDefaultsToSystem() throws {
        let suite = "MissionControlTests.Appearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppearancePreferenceStore(defaults: defaults)

        XCTAssertEqual(AppearancePreferenceStore.key, "hermes.appearance.v1")
        XCTAssertEqual(store.load(), .system)
        store.save(.dark)
        XCTAssertEqual(store.load(), .dark)
        let data = try XCTUnwrap(defaults.data(forKey: AppearancePreferenceStore.key))
        let record = try JSONDecoder().decode(AppearancePreferenceRecord.self, from: data)
        XCTAssertEqual(record.version, 1)
    }

    func testRosterContainsAllProfilesAndMapsEverySourceAndLegacyAlias() {
        let cards = AgentRoster.makeCards(agents: [], requests: [], isDemo: false)
        XCTAssertEqual(cards.compactMap(\.callsign), AgentRoster.profiles.map(\.callsign))
        XCTAssertEqual(AgentRoster.profiles.count, 17)
        let expected: [(String, String, String)] = [
            ("xavier", "X-Men", "agentic-orchestrator"),
            ("storm", "X-Men", "azure-cloud-architect"),
            ("colossus", "X-Men", "aws-cloud-architect"),
            ("sage", "X-Men", "google-cloud-architect"),
            ("dazzler", "X-Men", "google-cloud-expert-designer"),
            ("magneto", "X-Men", "terraform-expert-engineer"),
            ("nightcrawler", "X-Men", "docker-senior-engineer"),
            ("rogue", "X-Men", "github-expert-engineer"),
            ("forge", "X-Men", "python-distinguished-engineer"),
            ("beast", "X-Men", "typescript-distinguished-engineer"),
            ("cyclops", "X-Men", "infrastructure-pr-reviewer"),
            ("bishop", "X-Men", "finops-professional-practitioner"),
            ("psylocke", "X-Men", "cloud-cybersecurity-engineer"),
            ("cap", "Avengers", "strategist"),
            ("loki", "Avengers", "writer"),
            ("fury", "Avengers", "editor"),
            ("spidey", "Avengers", "social"),
        ]
        XCTAssertEqual(
            AgentRoster.profiles.map(\.callsign),
            expected.map { $0.0 })
        for (profile, expectedProfile) in zip(AgentRoster.profiles, expected) {
            XCTAssertEqual(profile.team, expectedProfile.1)
            XCTAssertEqual(profile.source, expectedProfile.2)
        }

        for profile in AgentRoster.profiles {
            XCTAssertEqual(AgentRoster.canonicalAssignee(profile.source), profile.callsign)
        }
        XCTAssertEqual(AgentRoster.canonicalAssignee("strategist"), "cap")
        XCTAssertEqual(AgentRoster.canonicalAssignee("writer"), "loki")
        XCTAssertEqual(AgentRoster.canonicalAssignee("editor"), "fury")
        XCTAssertEqual(AgentRoster.canonicalAssignee("social"), "spidey")
    }

    func testRosterMergesCurrentAndLegacyActivityWithReportedCounts() throws {
        let agents = [
            agent("cap", role: "Captain", runs: 2, done: 1, failed: 0),
            agent("strategist", role: "Legacy source", runs: 3, done: 2, failed: 1),
        ]
        let currentTask = request("task-live", status: .running, assignee: "strategist")
        let card = try XCTUnwrap(
            AgentRoster.makeCards(agents: agents, requests: [currentTask], isDemo: false)
                .first { $0.callsign == "cap" })

        XCTAssertEqual(card.runCount, 5)
        XCTAssertEqual(card.doneCount, 3)
        XCTAssertEqual(card.failedCount, 1)
        XCTAssertEqual(card.currentTaskID, "task-live")
        XCTAssertEqual(card.workState, .working)
        XCTAssertTrue(card.activityNote?.contains("cap") == true)
        XCTAssertTrue(card.activityNote?.contains("strategist") == true)
    }

    func testRosterShowsReportedBlockedAndIdleActivityWithoutGuessingMissingFields() throws {
        let agents = [
            agent("cap", role: "Strategist", reportedState: .working),
            agent(
                "storm",
                role: "Architect",
                reportedState: .blocked,
                recentTask: AgentRecentTask(id: "sample-task", status: .blocked),
                recentTaskRecord: .available),
            agent(
                "sage",
                role: "Designer",
                reportedState: .idle,
                recentTaskRecord: .noTask,
                idleSince: "2026-12-10T10:00:00Z"),
            agent("colossus", role: "Engineer"),
        ]
        let cards = AgentRoster.makeCards(agents: agents, requests: [], isDemo: false)
        let working = try XCTUnwrap(cards.first { $0.callsign == "cap" })
        let blocked = try XCTUnwrap(cards.first { $0.callsign == "storm" })
        let idle = try XCTUnwrap(cards.first { $0.callsign == "sage" })
        let older = try XCTUnwrap(cards.first { $0.callsign == "colossus" })

        XCTAssertEqual(working.reportedStateLabel, "Working")
        XCTAssertEqual(blocked.reportedStateLabel, "Blocked")
        XCTAssertEqual(blocked.recentTaskSummary, "Most recent task: Stuck")
        XCTAssertEqual(idle.reportedStateLabel, "Idle")
        XCTAssertEqual(idle.recentTaskSummary, "No recent task recorded.")
        XCTAssertEqual(idle.idleSince, "2026-12-10T10:00:00Z")
        XCTAssertEqual(older.reportedStateLabel, "Status not reported")
        XCTAssertNil(older.recentTaskSummary)
        XCTAssertNil(older.idleSince)
    }

    func testDefaultAndUnknownProfilesUseStableFallbackWithoutInventedTeamOrCallsign() throws {
        let records = [
            agent("default", role: "Bridge default"),
            agent("unknown-sentinel", role: "Custom source"),
        ]
        let cards = AgentRoster.makeCards(agents: records, requests: [], isDemo: false)
        let defaultCard = try XCTUnwrap(cards.first { $0.displayName == "default" })
        let unknownCard = try XCTUnwrap(cards.first { $0.displayName == "unknown-sentinel" })

        XCTAssertNil(defaultCard.callsign)
        XCTAssertNil(defaultCard.team)
        XCTAssertEqual(defaultCard.look, AgentRoster.fallbackLook(for: "default"))
        XCTAssertEqual(unknownCard.look, AgentRoster.fallbackLook(for: "unknown-sentinel"))
        XCTAssertEqual(
            AgentRoster.stableHash("unknown-sentinel"),
            AgentRoster.stableHash("unknown-sentinel"))
        XCTAssertNil(unknownCard.team)
        XCTAssertNil(unknownCard.callsign)
    }

    func testDemoAgentCardsUseFallbackCharactersInsteadOfTheLiveRoster() throws {
        let sample = agent("demo-agent", role: "Sample coordinator", runs: 3)
        let cards = AgentRoster.makeCards(agents: [sample], requests: [], isDemo: true)
        let card = try XCTUnwrap(cards.first)

        XCTAssertEqual(cards.count, 1)
        XCTAssertTrue(card.isDemo)
        XCTAssertNil(card.callsign)
        XCTAssertNil(card.team)
        XCTAssertEqual(card.look, AgentRoster.fallbackLook(for: "demo-agent"))
    }

    func testInsightsStatusAttentionWorkloadAndWorthyActivityDerivations() throws {
        let tasks = [
            request("triage", status: .triage, assignee: "strategist", tenant: "alpha"),
            request("todo", status: .todo, assignee: "cap", tenant: "alpha"),
            request("ready", status: .ready, assignee: "cap", tenant: "beta"),
            request("blocked", status: .blocked, assignee: "unassigned", tenant: "beta"),
            request("review", status: .review, assignee: "writer", tenant: "alpha"),
            request("done", status: .done, assignee: "xavier", tenant: "alpha"),
            request("archived", status: .archived, assignee: "xavier", tenant: "alpha"),
        ]
        let events = [
            event(1, task: "blocked", type: "blocked", message: "Waiting for a response."),
            event(2, task: "blocked", type: "blocked", payload: #"{"reason":"review-required: inspect"}"#),
            event(3, task: "blocked", type: "gave_up"),
            event(4, task: "done", type: "worker_lost"),
            event(5, task: "archived", type: "protocol_violation"),
            event(6, task: "blocked", type: "crashed"),
            event(7, task: "blocked", type: "heartbeat"),
            event(8, task: "done", type: "completed"),
        ]

        let counts = NativeInsights.statusCounts(tasks)
        XCTAssertEqual(counts[.triage], 1)
        XCTAssertEqual(counts[.todo], 1)
        XCTAssertEqual(counts[.done], 1)
        XCTAssertEqual(counts[.archived], 1)

        let attention = NativeInsights.needsAttention(requests: tasks, events: events)
        XCTAssertEqual(attention.blocked.map(\.id), ["blocked"])
        XCTAssertEqual(attention.review.map(\.id), ["review"])
        XCTAssertEqual(attention.approvalRequired.map(\.id), ["blocked"])
        XCTAssertEqual(attention.terminalFailures.map(\.eventId), [3])
        XCTAssertEqual(attention.loadedEventCount, events.count)

        let workload = NativeInsights.workload(tasks)
        XCTAssertEqual(workload.first { $0.assignee == "cap" && $0.group == .queued }?.count, 3)
        XCTAssertEqual(workload.first { $0.assignee == "unassigned" && $0.group == .blocked }?.count, 1)
        XCTAssertEqual(workload.first { $0.assignee == "loki" && $0.group == .review }?.count, 1)
        XCTAssertFalse(workload.contains { $0.assignee == "xavier" })

        let tenantCounts = NativeInsights.tenantCounts(tasks)
        XCTAssertEqual(tenantCounts.first { $0.tenant == "alpha" }?.count, 3)
        XCTAssertEqual(tenantCounts.first { $0.tenant == "beta" }?.count, 2)

        let activity = NativeInsights.worthyActivity(events)
        XCTAssertEqual(activity.map(\.event.eventId), [8, 5, 4, 3, 2, 1])
        XCTAssertEqual(activity.first?.kind, .completed)
        XCTAssertFalse(activity.contains { $0.event.type == "crashed" || $0.event.type == "heartbeat" })
    }

    func testInsightsDeduplicateRepeatedTaskAndEventIDs() {
        let requests = [
            request("duplicate", status: .blocked, assignee: "cap"),
            request("duplicate", status: .done, assignee: "cap"),
        ]
        let events = [
            event(4, task: "duplicate", type: "blocked", message: "review-required: please review"),
            event(4, task: "duplicate", type: "completed"),
            event(5, task: "duplicate", type: "gave_up"),
            event(5, task: "duplicate", type: "worker_lost"),
        ]

        let attention = NativeInsights.needsAttention(requests: requests, events: events)
        XCTAssertEqual(attention.blocked.map(\.id), ["duplicate"])
        XCTAssertEqual(attention.approvalRequired.map(\.id), ["duplicate"])
        XCTAssertEqual(attention.terminalFailures.map(\.eventId), [5])
        XCTAssertEqual(attention.loadedEventCount, events.count)

        let activity = NativeInsights.worthyActivity(events)
        XCTAssertEqual(activity.map(\.event.eventId), [5, 4])
        XCTAssertEqual(activity.map(\.event.type), ["gave_up", "blocked"])
        XCTAssertEqual(Set(activity.map(\.id)).count, activity.count)
    }

    func testNativeVerificationEligibilityRejectsDemoOfflineMismatchAndUnknownIdentity() {
        let liveEnvironment = DataSource.environment(id: "env-a")
        let passingReport = verificationReport(
            identity: .passed("match"),
            board: .passed("read"),
            agents: .passed("read"),
            events: .passed("read"),
            outputs: .passed("read"))
        XCTAssertTrue(NativeCapabilityPosture.canStartVerification(
            source: liveEnvironment, connection: .live, identityState: .verified,
            storedIdentityMatches: true, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canStartVerification(
            source: .demo, connection: .live, identityState: .verified,
            storedIdentityMatches: true, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canStartVerification(
            source: liveEnvironment, connection: .offline, identityState: .verified,
            storedIdentityMatches: true, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canStartVerification(
            source: liveEnvironment, connection: .cached, identityState: .verified,
            storedIdentityMatches: true, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canStartVerification(
            source: liveEnvironment, connection: .live, identityState: .mismatch,
            storedIdentityMatches: false, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canStartVerification(
            source: liveEnvironment, connection: .live, identityState: .unverified,
            storedIdentityMatches: false, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canStartVerification(
            source: liveEnvironment, connection: .live, identityState: .verified,
            storedIdentityMatches: false, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canStartVerification(
            source: liveEnvironment, connection: .live, identityState: .verified,
            storedIdentityMatches: true, tokenPresent: false))

        XCTAssertFalse(NativeCapabilityPosture.canEnable(
            report: passingReport, source: .demo, identityState: .verified,
            connection: .live, storedIdentityMatches: true, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canEnable(
            report: passingReport, source: liveEnvironment, identityState: .verified,
            connection: .offline, storedIdentityMatches: true, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canEnable(
            report: passingReport, source: liveEnvironment, identityState: .mismatch,
            connection: .live, storedIdentityMatches: false, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canEnable(
            report: passingReport, source: liveEnvironment, identityState: .unverified,
            connection: .live, storedIdentityMatches: false, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canEnable(
            report: passingReport, source: liveEnvironment, identityState: .verified,
            connection: .live, storedIdentityMatches: false, tokenPresent: true))
    }

    func testNativeVerificationRequiresIdentityBoardAndAgentsButNotOptionalReads() throws {
        let source = DataSource.environment(id: "env-a")
        let optionalFailures = verificationReport(
            identity: .passed("match"),
            board: .passed("read"),
            agents: .passed("read"),
            events: .failed("events unavailable"),
            outputs: .failed("outputs unavailable"))
        XCTAssertTrue(optionalFailures.coreReadsPassed)
        XCTAssertFalse(optionalFailures.eventsAvailable)
        XCTAssertFalse(optionalFailures.outputsAvailable)
        XCTAssertTrue(NativeCapabilityPosture.canEnable(
            report: optionalFailures,
            source: source,
            identityState: .verified,
            connection: .live,
            storedIdentityMatches: true,
            tokenPresent: true))
        let optionalOff = NativeCapabilityPosture.enable(
            environment(id: "env-a"), report: optionalFailures, verifiedAt: "verified-time")
        let optionalOffFlags = try XCTUnwrap(optionalOff.verifiedCapabilities?.flags)
        XCTAssertFalse(optionalOffFlags.execution.events)
        XCTAssertFalse(optionalOffFlags.outputs.list)
        XCTAssertFalse(optionalOffFlags.outputs.preview)

        for report in [
            verificationReport(identity: .failed("identity mismatch"), board: .passed("read"), agents: .passed("read"), events: .passed("read"), outputs: .passed("read")),
            verificationReport(identity: .passed("match"), board: .failed("board unavailable"), agents: .passed("read"), events: .passed("read"), outputs: .passed("read")),
            verificationReport(identity: .passed("match"), board: .passed("read"), agents: .failed("agents unavailable"), events: .passed("read"), outputs: .passed("read")),
        ] {
            XCTAssertFalse(report.coreReadsPassed)
            XCTAssertFalse(NativeCapabilityPosture.canEnable(
                report: report,
                source: source,
                identityState: .verified,
                connection: .live,
                storedIdentityMatches: true,
                tokenPresent: true))
        }
    }

    func testExplicitEnablementStoresOnlyAllowedFlagsForOneEnvironment() throws {
        let report = verificationReport(
            identity: .passed("match"),
            board: .passed("read"),
            agents: .passed("read"),
            events: .failed("events unavailable"),
            outputs: .passed("read"))
        let environmentA = environment(id: "env-a")
        let environmentB = environment(id: "env-b")

        let enabledA = NativeCapabilityPosture.enable(
            environmentA, report: report, verifiedAt: "verified-time")
        let untouchedB = NativeCapabilityPosture.enable(
            environmentB, report: report, verifiedAt: "verified-time")
        let flags = try XCTUnwrap(enabledA.verifiedCapabilities?.flags)

        XCTAssertEqual(enabledA.verifiedCapabilities?.verifiedAt, "verified-time")
        XCTAssertNil(untouchedB.verifiedCapabilities)
        XCTAssertTrue(flags.requests.read)
        XCTAssertTrue(flags.requests.create)
        XCTAssertTrue(flags.requests.comment)
        XCTAssertTrue(flags.requests.reassign)
        XCTAssertTrue(flags.requests.block)
        XCTAssertTrue(flags.requests.unblock)
        XCTAssertTrue(flags.requests.archive)
        XCTAssertTrue(flags.agents.list)
        XCTAssertTrue(flags.agents.status)
        XCTAssertTrue(flags.agents.activity)
        XCTAssertTrue(flags.execution.history)
        XCTAssertFalse(flags.execution.events)
        XCTAssertTrue(flags.execution.stop)
        XCTAssertTrue(flags.outputs.list)
        XCTAssertTrue(flags.outputs.preview)
        XCTAssertFalse(flags.requests.complete)
        XCTAssertFalse(flags.execution.cancel)
        XCTAssertFalse(flags.outputs.approve)
        XCTAssertFalse(flags.push.subscribe)

        let mismatch = HermesCapabilities.effective(verified: flags, identityState: .mismatch)
        XCTAssertTrue(mismatch.requests.read)
        XCTAssertFalse(mismatch.requests.create)
        XCTAssertFalse(mismatch.outputs.list)
        let unverified = HermesCapabilities.effective(verified: flags, identityState: .unverified)
        XCTAssertTrue(unverified.requests.read)
        XCTAssertFalse(unverified.requests.create)
        XCTAssertFalse(unverified.execution.stop)

        let revoked = NativeCapabilityPosture.revoke(enabledA)
        XCTAssertNil(revoked.verifiedCapabilities)
        XCTAssertEqual(revoked.name, enabledA.name)
        XCTAssertEqual(revoked.bridgeUrl, enabledA.bridgeUrl)
        XCTAssertEqual(revoked.identity, enabledA.identity)
        let readOnly = HermesCapabilities.effective(
            verified: revoked.verifiedCapabilities?.flags,
            identityState: .verified)
        XCTAssertFalse(readOnly.requests.create)
        XCTAssertFalse(readOnly.outputs.list)
        XCTAssertTrue(readOnly.requests.read)

        let allReadsReport = verificationReport(
            identity: .passed("match"),
            board: .passed("read"),
            agents: .passed("read"),
            events: .passed("read"),
            outputs: .passed("read"))
        let fullyEnabled = NativeCapabilityPosture.enable(
            environment(id: "env-a"), report: allReadsReport, verifiedAt: "verified-time")
        XCTAssertTrue(fullyEnabled.verifiedCapabilities?.flags.execution.events == true)
        XCTAssertTrue(fullyEnabled.verifiedCapabilities?.flags.outputs.list == true)
        XCTAssertTrue(fullyEnabled.verifiedCapabilities?.flags.outputs.preview == true)
    }

    private func verificationReport(
        identity: NativeProbeOutcome,
        board: NativeProbeOutcome,
        agents: NativeProbeOutcome,
        events: NativeProbeOutcome,
        outputs: NativeProbeOutcome
    ) -> NativeReadVerificationReport {
        NativeReadVerificationReport(environmentID: "env-a", results: [
            .init(probe: .identity, outcome: identity),
            .init(probe: .board, outcome: board),
            .init(probe: .agents, outcome: agents),
            .init(probe: .events, outcome: events),
            .init(probe: .outputs, outcome: outputs),
        ])
    }

    private func environment(id: String) -> EnvironmentEntry {
        EnvironmentEntry(
            id: id,
            name: id,
            kind: "bridge",
            bridgeUrl: "",
            verifiedCapabilities: nil,
            identity: nil)
    }

    private func request(
        _ id: String,
        status: HermesRequestStatus,
        assignee: String,
        tenant: String = "default"
    ) -> HermesRequest {
        HermesRequest(
            id: id,
            title: id,
            body: "",
            status: status,
            assignee: assignee,
            tenant: tenant,
            createdAt: "")
    }

    private func agent(
        _ name: String,
        role: String,
        runs: Int? = nil,
        done: Int? = nil,
        failed: Int? = nil,
        reportedState: NativeAgentState? = nil,
        recentTask: AgentRecentTask? = nil,
        recentTaskRecord: AgentRecentTaskRecord? = nil,
        idleSince: String? = nil
    ) -> HermesAgent {
        HermesAgent(
            name: name,
            role: role,
            description: "",
            availability: "not used for roster state",
            currentRequestId: nil,
            runCount: runs,
            doneCount: done,
            failedCount: failed,
            lastActive: nil,
            reportedState: reportedState,
            recentTask: recentTask,
            recentTaskRecord: recentTaskRecord,
            idleSince: idleSince)
    }

    private func event(
        _ id: Int,
        task: String,
        type: String,
        message: String = "",
        payload: String = ""
    ) -> HermesBoardEvent {
        HermesBoardEvent(
            eventId: id,
            taskId: task,
            taskTitle: task,
            taskStatus: "",
            type: type,
            actor: "",
            message: message,
            createdAt: "",
            payloadText: payload)
    }
}
