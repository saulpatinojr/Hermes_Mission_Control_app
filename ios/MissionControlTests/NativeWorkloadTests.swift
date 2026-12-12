import Foundation
import XCTest
@testable import MissionControl

final class NativeWorkloadTests: XCTestCase {
    func testCountersDedupeRequestsAndOmitStoppedCountUntilEventsLoad() {
        let requests = [
            task("work", assignee: "storm", status: .running),
            task("queue", assignee: "sage", status: .ready),
            task("stuck", assignee: "forge", status: .blocked),
            task("review", assignee: "rogue", status: .review),
            task("unassigned", assignee: "", status: .todo),
            task("work", assignee: "storm", status: .blocked),
            task("finished", assignee: "cap", status: .done),
            task("archived", assignee: "thor", status: .archived),
        ]
        let unloaded = NativeWorkloadSnapshot.derive(
            requests: requests,
            events: [],
            eventsLoaded: false)

        XCTAssertEqual(unloaded.counter(.workingNow)?.count, 1)
        XCTAssertEqual(unloaded.counter(.linedUp)?.count, 2)
        XCTAssertEqual(unloaded.counter(.stuck)?.count, 1)
        XCTAssertEqual(unloaded.counter(.waitingForReview)?.count, 1)
        XCTAssertEqual(unloaded.counter(.unassigned)?.count, 1)
        XCTAssertNil(unloaded.counter(.stoppedUnexpectedly)?.count)
        XCTAssertEqual(unloaded.activeTaskCount, 5)

        let loadedEmpty = NativeWorkloadSnapshot.derive(
            requests: requests,
            events: [],
            eventsLoaded: true)
        XCTAssertEqual(loadedEmpty.counter(.stoppedUnexpectedly)?.count, 0)

        let loaded = NativeWorkloadSnapshot.derive(
            requests: requests,
            events: [event(1, task: "queue", type: "worker_lost")],
            eventsLoaded: true)
        XCTAssertEqual(loaded.counter(.stoppedUnexpectedly)?.count, 1)
        XCTAssertEqual(loaded.counter(.stoppedUnexpectedly)?.tasks?.first?.id, "queue")
    }

    func testWorkloadLevelBoundariesAndNeedsYouPrecedence() {
        XCTAssertEqual(derive([]).level, .quiet)
        XCTAssertEqual(derive([task("working", assignee: "storm", status: .running)]).level, .steady)
        XCTAssertEqual(
            derive([
                task("working", assignee: "storm", status: .running),
                task("queued", assignee: "sage", status: .ready),
            ]).level,
            .steady,
            "Lined-up plus unassigned equals working, so the pile-up threshold is not crossed.")
        XCTAssertEqual(
            derive([
                task("working", assignee: "storm", status: .running),
                task("queued-one", assignee: "sage", status: .ready),
                task("queued-two", assignee: "rogue", status: .todo),
            ]).level,
            .pilingUp)
        XCTAssertEqual(
            derive([
                task("working", assignee: "storm", status: .running),
                task("working-two", assignee: "sage", status: .running),
                task("unassigned", assignee: "", status: .ready),
            ]).level,
            .needsYou,
            "Unassigned work at the threshold still needs a person to assign it.")
        XCTAssertEqual(
            derive([
                task("working", assignee: "storm", status: .running),
                task("unassigned", assignee: "", status: .ready),
                task("queued", assignee: "sage", status: .todo),
            ]).level,
            .pilingUp)
        XCTAssertEqual(derive([task("review", assignee: "rogue", status: .review)]).level, .steady)
        XCTAssertEqual(derive([task("stuck", assignee: "forge", status: .blocked)]).level, .needsYou)

        let recovered = NativeWorkloadSnapshot.derive(
            requests: [task("recovered", assignee: "storm", status: .running)],
            events: [event(1, task: "recovered", type: "worker_lost")],
            eventsLoaded: true)
        XCTAssertEqual(recovered.level, .steady)
        XCTAssertEqual(recovered.counter(.stoppedUnexpectedly)?.count, 0)
    }

    func testLoadedTerminalFailureMakesLevelNeedsYou() {
        let snapshot = NativeWorkloadSnapshot.derive(
            requests: [task("stopped", assignee: "sage", status: .ready)],
            events: [event(1, task: "stopped", type: "gave_up")],
            eventsLoaded: true)
        XCTAssertEqual(snapshot.level, .needsYou)
        XCTAssertEqual(snapshot.counter(.stoppedUnexpectedly)?.count, 1)
    }

    func testDocumentPlacementCapsAtThreeAndKeepsUnknownProducerInTray() throws {
        XCTAssertEqual(OfficeDocumentPlacement.defaultLimitPerDesk, 3)
        let cards = AgentRoster.makeCards(agents: [], requests: [], isDemo: false)
        let outputs = [
            output("one", task: "task-one", producer: "xavier", createdAt: "2025-01-01T10:00:00Z"),
            output("two", task: "task-two", producer: "xavier", createdAt: "2025-01-02T10:00:00Z"),
            output("three", task: "task-three", producer: "xavier", createdAt: "2025-01-03T10:00:00Z"),
            output("four", task: "task-four", producer: "xavier", createdAt: "2025-01-04T10:00:00Z"),
            output("outside", task: "task-five", producer: "unlisted-profile", createdAt: "2025-01-05T10:00:00Z"),
        ]
        let placement = OfficeDocumentPlacement.derive(
            outputs: outputs,
            cards: cards,
            outputsLoaded: true,
            outputsAllowed: true,
            isDemo: false)

        let xavier = try XCTUnwrap(cards.first { $0.callsign == "xavier" })
        XCTAssertEqual(placement.byOccupantID[xavier.id]?.outputs.map(\.id), ["four", "three", "two"])
        XCTAssertEqual(placement.byOccupantID[xavier.id]?.remainingCount, 1)
        XCTAssertEqual(placement.inTray.map(\.id), ["outside"])
    }

    func testDocumentPlacementHidesUnloadedDisabledAndDemoOutputs() {
        let cards = AgentRoster.makeCards(agents: [], requests: [], isDemo: false)
        let outputs = [output("one", task: "task", producer: "xavier")]
        for placement in [
            OfficeDocumentPlacement.derive(
                outputs: outputs, cards: cards, outputsLoaded: false, outputsAllowed: true, isDemo: false),
            OfficeDocumentPlacement.derive(
                outputs: outputs, cards: cards, outputsLoaded: true, outputsAllowed: false, isDemo: false),
            OfficeDocumentPlacement.derive(
                outputs: outputs, cards: cards, outputsLoaded: true, outputsAllowed: true, isDemo: true),
        ] {
            XCTAssertTrue(placement.byOccupantID.isEmpty)
            XCTAssertTrue(placement.inTray.isEmpty)
        }
    }

    func testProvenanceBadgesIncludeOnlyAvailableBoardFacts() {
        let missingTaskOutput = output(
            "file",
            task: "gone",
            producer: "storm",
            runID: nil,
            size: nil,
            available: false)
        let missing = OutputProvenanceSummary.derive(
            output: missingTaskOutput,
            task: nil,
            provenance: nil,
            content: nil)
        XCTAssertEqual(
            missing.badges.filter { $0.hasPrefix("This task") },
            ["This task isn’t on the current board"])
        XCTAssertFalse(missing.badges.contains("Work session recorded"))
        XCTAssertNil(missing.sizeLabel)
        XCTAssertEqual(missing.availability, .unavailable)

        let withRun = OutputProvenanceSummary.derive(
            output: output("file", task: "task", producer: "storm", runID: "run-1"),
            task: task("task", assignee: "storm", status: .done),
            provenance: nil,
            content: nil)
        XCTAssertTrue(withRun.badges.contains("Work session recorded"))
        XCTAssertTrue(withRun.badges.contains("For task"))
    }

    func testProvenanceAvailabilityDistinguishesUnavailableMissingAndTruncatedPreview() throws {
        let availableOutput = output("file", task: "task", producer: "storm")
        let missing = OutputProvenanceSummary.derive(
            output: availableOutput,
            task: nil,
            provenance: nil,
            content: HermesOutputContent(
                content: nil, preview: nil, truncated: false, previewTruncated: false,
                metadataOnly: false, missing: true))
        XCTAssertEqual(missing.availability, .missing)
        XCTAssertEqual(missing.availability.message, "The latest report says this document is no longer available.")

        let unavailableProvenance = try HermesOutputProvenance.map(json(#"{"ok":true,"available":false}"#))
        let unavailable = OutputProvenanceSummary.derive(
            output: availableOutput,
            task: nil,
            provenance: unavailableProvenance,
            content: nil)
        XCTAssertEqual(unavailable.availability, .unavailable)

        let partial = OutputProvenanceSummary.derive(
            output: availableOutput,
            task: nil,
            provenance: nil,
            content: HermesOutputContent(
                content: "part", preview: "part", truncated: false, previewTruncated: true,
                metadataOnly: false, missing: false))
        XCTAssertEqual(partial.availability, .partial)
        XCTAssertEqual(partial.availability.message, "Only part of the document is available.")
    }

    func testPressureDecoderPreservesUnknownAndMismatchWithoutInventingZeros() throws {
        let payload = try json(#"""
        {
          "ok": true,
          "derived": true,
          "as_of": "2026-12-10T10:00:00Z",
          "basis": {"source": "events", "score": null},
          "tasks": [{
            "task_id": "task-a",
            "status": "blocked",
            "time_in_state_seconds": {"blocked": 12.5, "unknown": null},
            "reconstruction_matches": false,
            "respawns": 2,
            "unrecognized_field": "ignored"
          }],
          "agents": [{"profile": "storm", "runs": 3}]
        }
        """#)
        let snapshot = try NativePressureSnapshot.map(payload)
        XCTAssertNil(snapshot.basis?.score)
        let item = try XCTUnwrap(snapshot.tasks?.first)
        XCTAssertEqual(
            item.timeInStateSeconds?["blocked"],
            Optional(NativePressureValue.seconds(12.5)))
        XCTAssertEqual(
            item.timeInStateSeconds?["unknown"],
            Optional(NativePressureValue.unknown))
        XCTAssertEqual(item.reconstructionMatches, false)
        XCTAssertEqual(item.respawns, 2)
        XCTAssertNil(item.consecutiveFailures)
        XCTAssertEqual(snapshot.agents?.first?.runs, 3)
        XCTAssertNil(snapshot.agents?.first?.activeRuns)
    }

    func testPressureDecoderTreatsInvalidIntervalsAsUnknownAndMissingAsMissing() throws {
        let snapshot = try NativePressureSnapshot.map(json(#"""
        {"ok":true,"tasks":[{"time_in_state_seconds":{"blocked":"not-a-number"}}]}
        """#))
        XCTAssertEqual(
            snapshot.tasks?.first?.timeInStateSeconds?["blocked"],
            Optional(NativePressureValue.unknown))
        XCTAssertNil(snapshot.tasks?.first?.respawns)
        XCTAssertEqual(NativePressureReadFailure.classify(statusCode: 404), .unsupported)
        XCTAssertEqual(NativePressureReadFailure.classify(statusCode: 401), .unauthorized)
        XCTAssertEqual(NativePressureReadFailure.classify(statusCode: 503), .transient)
    }

    func testProvenanceDecoderMapsConfidenceAndOptionalReferences() throws {
        for confidence in ["verified", "partial", "external"] {
            let snapshot = try HermesOutputProvenance.map(json("""
            {"ok":true,"confidence":"\(confidence)","available":true,
             "contributors":[{"profile":"storm","task_id":"task-a"}],
             "references":[{"run_id":7,"outcome":"succeeded"}],
             "span_provenance":null,"ignored":true}
            """))
            XCTAssertEqual(snapshot.confidence, OutputConfidence(rawValue: confidence))
            XCTAssertEqual(snapshot.contributors.first?.profile, "storm")
            XCTAssertEqual(snapshot.references.first?.runID, "7")
            XCTAssertNil(snapshot.size)
            XCTAssertNil(snapshot.fileMtime)
            XCTAssertEqual(snapshot.available, Optional(true))
        }

        let sparse = try HermesOutputProvenance.map(json(#"{"ok":true}"#))
        XCTAssertNil(sparse.confidence)
        XCTAssertNil(sparse.available)
        XCTAssertTrue(sparse.contributors.isEmpty)
        XCTAssertTrue(sparse.references.isEmpty)
    }

    func testAuthenticatedReadRequestsKeepTokenOutOfURL() throws {
        let token = "unit-test-value"
        let request = try BridgeClient.makeReadRequest(
            baseURLString: "https://bridge.invalid",
            path: BridgeReadRoute.pressure,
            token: token)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Bridge-Token"), token)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertNil(request.url?.query)
        XCTAssertFalse(request.url?.absoluteString.contains(token) ?? true)

        let noToken = try BridgeClient.makeReadRequest(
            baseURLString: "https://bridge.invalid",
            path: BridgeReadRoute.outputProvenance("task /one", outputID: "art:/file"),
            token: nil)
        XCTAssertNil(noToken.value(forHTTPHeaderField: "X-Bridge-Token"))
        XCTAssertTrue(noToken.url?.absoluteString.contains("%2F") == true)
    }

    func testOutputProvenance404And410UseBoardFactsFallback() throws {
        XCTAssertNil(try BridgeClient.mapOutputProvenanceResponse(statusCode: 404, payload: nil))
        XCTAssertNil(try BridgeClient.mapOutputProvenanceResponse(statusCode: 410, payload: nil))
        XCTAssertThrowsError(try BridgeClient.mapOutputProvenanceResponse(statusCode: 500, payload: nil))
    }

    private func derive(_ requests: [HermesRequest]) -> NativeWorkloadSnapshot {
        NativeWorkloadSnapshot.derive(requests: requests, events: [], eventsLoaded: true)
    }

    private func task(
        _ id: String,
        assignee: String,
        status: HermesRequestStatus
    ) -> HermesRequest {
        HermesRequest(
            id: id,
            title: id,
            body: "",
            status: status,
            assignee: assignee,
            tenant: "default",
            createdAt: "2025-01-01T00:00:00Z")
    }

    private func event(_ id: Int, task taskID: String, type: String) -> HermesBoardEvent {
        HermesBoardEvent(
            eventId: id,
            taskId: taskID,
            taskTitle: taskID,
            taskStatus: "",
            type: type,
            actor: "",
            message: "",
            createdAt: "2025-01-01T00:00:00Z",
            payloadText: "")
    }

    private func output(
        _ id: String,
        task taskID: String,
        producer: String,
        runID: String? = "run",
        size: Int? = 128,
        available: Bool = true,
        createdAt: String = "2025-01-01T00:00:00Z"
    ) -> HermesOutput {
        HermesOutput(
            id: id,
            taskId: taskID,
            runId: runID,
            title: id,
            producingAgent: producer,
            status: .ready,
            kind: .file,
            contentType: "text/plain",
            size: size,
            createdAt: createdAt,
            available: available)
    }

    private func json(_ text: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(text.utf8))
    }
}
