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

    func testNativeCapabilitySetIsConditionalAndRevokesToReadOnly() throws {
        let outputOff = NativeCapabilityPosture.verifiedSet(outputsAvailable: false)
        XCTAssertTrue(outputOff.requests.read)
        XCTAssertTrue(outputOff.requests.create)
        XCTAssertTrue(outputOff.requests.comment)
        XCTAssertTrue(outputOff.requests.reassign)
        XCTAssertTrue(outputOff.requests.block)
        XCTAssertTrue(outputOff.requests.unblock)
        XCTAssertTrue(outputOff.requests.archive)
        XCTAssertTrue(outputOff.execution.stop)
        XCTAssertTrue(outputOff.agents.list)
        XCTAssertTrue(outputOff.execution.history)
        XCTAssertTrue(outputOff.execution.events)
        XCTAssertFalse(outputOff.outputs.list)
        XCTAssertFalse(outputOff.outputs.preview)
        XCTAssertFalse(outputOff.requests.complete)
        XCTAssertFalse(outputOff.execution.cancel)
        XCTAssertFalse(outputOff.outputs.approve)
        XCTAssertFalse(outputOff.push.subscribe)

        let outputOn = NativeCapabilityPosture.verifiedSet(outputsAvailable: true)
        XCTAssertTrue(outputOn.outputs.list)
        XCTAssertTrue(outputOn.outputs.preview)
        XCTAssertFalse(outputOn.outputs.approve)
        let mismatch = HermesCapabilities.effective(verified: outputOn, identityState: .mismatch)
        XCTAssertTrue(mismatch.requests.read)
        XCTAssertTrue(mismatch.agents.list)
        XCTAssertTrue(mismatch.execution.events)
        XCTAssertFalse(mismatch.requests.create)
        XCTAssertFalse(mismatch.execution.stop)
        XCTAssertFalse(mismatch.outputs.list)
        XCTAssertFalse(mismatch.outputs.preview)
        let unverified = HermesCapabilities.effective(verified: outputOn, identityState: .unverified)
        XCTAssertTrue(unverified.requests.read)
        XCTAssertFalse(unverified.requests.create)
        XCTAssertFalse(unverified.execution.stop)
        XCTAssertFalse(unverified.outputs.list)
        XCTAssertFalse(unverified.push.subscribe)

        let report = NativeReadVerificationReport(environmentID: "env-a", results: [
            .init(probe: .identity, outcome: .passed("match")),
            .init(probe: .board, outcome: .passed("read")),
            .init(probe: .agents, outcome: .passed("read")),
            .init(probe: .events, outcome: .passed("read")),
            .init(probe: .outputs, outcome: .failed("route unavailable")),
        ])
        XCTAssertTrue(NativeCapabilityPosture.canEnable(
            report: report, identityState: .verified, connection: .live, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canEnable(
            report: report, identityState: .mismatch, connection: .live, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canEnable(
            report: report, identityState: .verified, connection: .cached, tokenPresent: true))
        XCTAssertFalse(NativeCapabilityPosture.canEnable(
            report: report, identityState: .verified, connection: .live, tokenPresent: false))

        let enabled = EnvironmentEntry(
            id: "env-a",
            name: "Primary",
            kind: "bridge",
            bridgeUrl: "",
            verifiedCapabilities: .init(flags: outputOff, verifiedAt: "2026-12-10T12:00:00Z"),
            identity: nil)
        let revoked = NativeCapabilityPosture.revoke(enabled)
        XCTAssertNil(revoked.verifiedCapabilities)
        XCTAssertEqual(revoked.name, enabled.name)
        XCTAssertEqual(revoked.identity, enabled.identity)
        let readOnly = HermesCapabilities.effective(verified: revoked.verifiedCapabilities?.flags, identityState: .verified)
        XCTAssertFalse(readOnly.requests.create)
        XCTAssertFalse(readOnly.outputs.list)
        XCTAssertTrue(readOnly.requests.read)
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
        failed: Int? = nil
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
            lastActive: nil)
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
