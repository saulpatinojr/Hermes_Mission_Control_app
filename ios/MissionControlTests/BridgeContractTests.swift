import XCTest
@testable import MissionControl

/// Contract tests for the increment-1 read path: URL rules, board
/// payload envelopes, the identity handshake classification, and the
/// per-environment capability posture. These mirror the web client's
/// adapter test coverage for the same contract points.
final class BridgeContractTests: XCTestCase {

    // MARK: - normalizeBridgeURL

    func testNormalizeAcceptsHTTPS() throws {
        XCTAssertEqual(try normalizeBridgeURL("https://bridge.example.test"), "https://bridge.example.test")
    }

    func testNormalizeStripsTrailingSlashesAndQuery() throws {
        XCTAssertEqual(try normalizeBridgeURL("https://bridge.example.test///"), "https://bridge.example.test")
        XCTAssertEqual(try normalizeBridgeURL("https://bridge.example.test/?foo=bar"), "https://bridge.example.test")
    }

    func testNormalizeRejectsRemoteHTTP() {
        XCTAssertThrowsError(try normalizeBridgeURL("http://bridge.example.test"))
    }

    func testNormalizeAllowsLoopbackHTTP() throws {
        XCTAssertEqual(try normalizeBridgeURL("http://localhost:8791"), "http://localhost:8791")
        XCTAssertEqual(try normalizeBridgeURL("http://127.0.0.1:8791"), "http://127.0.0.1:8791")
    }

    func testNormalizeRejectsCredentialsAndTokenInURL() {
        XCTAssertThrowsError(try normalizeBridgeURL("https://user:pass@bridge.example.test"))
        XCTAssertThrowsError(try normalizeBridgeURL("https://bridge.example.test/?token=secret"))
    }

    func testNormalizeRejectsNonHTTP() {
        XCTAssertThrowsError(try normalizeBridgeURL("ftp://bridge.example.test"))
        XCTAssertThrowsError(try normalizeBridgeURL("bridge.example.test"))
    }

    // MARK: - collectTasks envelopes

    private func json(_ text: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(text.utf8))
    }

    func testCollectTasksFromArrayEnvelope() throws {
        let payload = try json(#"[{"id":"t1","title":"One","status":"todo"}]"#)
        let tasks = try BridgeClient.collectTasks(payload)
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0]["id"] as? String, "t1")
    }

    func testCollectTasksFromTasksKey() throws {
        let payload = try json(#"{"tasks":[{"id":"t1","title":"One","status":"todo"}]}"#)
        XCTAssertEqual(try BridgeClient.collectTasks(payload).count, 1)
    }

    func testCollectTasksFromColumnsArray() throws {
        let payload = try json(#"{"columns":[{"status":"running","tasks":[{"id":"t1","title":"One"}]}]}"#)
        let tasks = try BridgeClient.collectTasks(payload)
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0]["status"] as? String, "running")
    }

    func testCollectTasksFromColumnsObject() throws {
        let payload = try json(#"{"columns":{"done":[{"id":"t1","title":"One"}]}}"#)
        let tasks = try BridgeClient.collectTasks(payload)
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0]["status"] as? String, "done")
    }

    func testCollectTasksRejectsUnknownShape() {
        XCTAssertThrowsError(try BridgeClient.collectTasks(["nope": 1]))
    }

    // MARK: - mapTask

    func testMapTaskMapsCoreFields() throws {
        let request = try BridgeClient.mapTask([
            "id": "t_1",
            "title": "Do the thing",
            "status": "RUNNING",
            "assignee": "forge",
            "tenant": "arch",
            "created_at": "2026-12-01T10:00:00Z",
            "body": "Details",
        ])
        XCTAssertEqual(request.id, "t_1")
        XCTAssertEqual(request.status, .running)
        XCTAssertEqual(request.assignee, "forge")
        XCTAssertEqual(request.tenant, "arch")
        XCTAssertEqual(request.createdAt, "2026-12-01T10:00:00Z")
    }

    func testMapTaskRejectsUnsupportedStatus() {
        XCTAssertThrowsError(try BridgeClient.mapTask(["id": "t", "title": "x", "status": "weird"]))
    }

    func testMapTaskDefaultsTenantAndAssignee() throws {
        let request = try BridgeClient.mapTask(["id": "t", "title": "x", "status": "todo"])
        XCTAssertEqual(request.tenant, "default")
        XCTAssertEqual(request.assignee, "unassigned")
    }

    func testMapAgentReadsReportedStateRecentTaskAndIdleTime() {
        let blocked = BridgeClient.mapAgent([
            "profile": ["name": "storm"],
            "state": "BLOCKED",
            "recent_task": ["id": "sample-task", "status": "blocked"],
            "idle_since": "2026-12-10T10:00:00Z",
            "runs": 4,
            "done": 2,
            "failed": 1,
            "last_active": "2026-12-10T09:00:00Z",
        ], requests: [])

        XCTAssertEqual(blocked.reportedState, .blocked)
        XCTAssertEqual(blocked.recentTaskRecord, .available)
        XCTAssertEqual(blocked.recentTask, AgentRecentTask(id: "sample-task", status: .blocked))
        XCTAssertNil(blocked.idleSince)
        XCTAssertEqual(blocked.runCount, 4)
        XCTAssertEqual(blocked.doneCount, 2)
        XCTAssertEqual(blocked.failedCount, 1)
        XCTAssertEqual(blocked.lastActive, "2026-12-10T09:00:00Z")

        let idle = BridgeClient.mapAgent([
            "profile": ["name": "sage"],
            "state": "idle",
            "recent_task": NSNull(),
            "idle_since": "2026-12-10T10:00:00Z",
        ], requests: [])
        XCTAssertEqual(idle.reportedState, .idle)
        XCTAssertEqual(idle.recentTaskRecord, .noTask)
        XCTAssertNil(idle.recentTask)
        XCTAssertEqual(idle.idleSince, "2026-12-10T10:00:00Z")
    }

    func testMapAgentOlderOrUnrecognizedResponseDoesNotInventActivity() {
        let older = BridgeClient.mapAgent([
            "profile": ["name": "older-agent"],
            "runs": 2,
            "last_active": "2026-12-10T09:00:00Z",
        ], requests: [])
        XCTAssertNil(older.reportedState)
        XCTAssertNil(older.recentTaskRecord)
        XCTAssertNil(older.recentTask)
        XCTAssertNil(older.idleSince)
        XCTAssertEqual(older.runCount, 2)

        let unrecognized = BridgeClient.mapAgent([
            "profile": ["name": "newer-agent"],
            "state": "unknown",
            "recent_task": ["status": "blocked"],
            "idle_since": "2026-12-10T10:00:00Z",
        ], requests: [])
        XCTAssertNil(unrecognized.reportedState)
        XCTAssertEqual(unrecognized.recentTaskRecord, .unavailable)
        XCTAssertNil(unrecognized.recentTask)
        XCTAssertNil(unrecognized.idleSince)
    }

    // MARK: - Identity classification

    func testIdentityClassification() {
        let recorded = BridgeIdentity(id: "env-a", name: "A", role: nil)
        let same = BridgeIdentity(id: "env-a", name: "A renamed", role: "primary")
        let different = BridgeIdentity(id: "env-b", name: "B", role: nil)
        XCTAssertEqual(classifyIdentity(recorded: recorded, reported: nil), .unverified)
        XCTAssertEqual(classifyIdentity(recorded: nil, reported: recorded), .verified)
        XCTAssertEqual(classifyIdentity(recorded: recorded, reported: same), .verified)
        XCTAssertEqual(classifyIdentity(recorded: recorded, reported: different), .mismatch)
    }

    // MARK: - Capability posture

    func testNewEnvironmentIsReadPosture() {
        let caps = HermesCapabilities.effective(verified: nil, identityState: .unverified)
        XCTAssertTrue(caps.requests.read)
        XCTAssertFalse(caps.requests.create)
        XCTAssertFalse(caps.requests.comment)
        XCTAssertFalse(caps.requests.block)
        XCTAssertFalse(caps.requests.archive)
        XCTAssertFalse(caps.execution.stop)
        XCTAssertFalse(caps.outputs.list)
        XCTAssertFalse(caps.push.subscribe)
        XCTAssertTrue(caps.agents.list)
        XCTAssertTrue(caps.execution.history)
    }

    func testVerifiedSetIsCappedByBaseline() {
        var verified = HermesCapabilities.contractBaseline
        verified.requests.create = false
        let caps = HermesCapabilities.effective(verified: verified, identityState: .verified)
        XCTAssertFalse(caps.requests.create)
        XCTAssertTrue(caps.requests.comment)
        // The baseline itself never offers complete/cancel/approve.
        XCTAssertFalse(caps.requests.complete)
        XCTAssertFalse(caps.execution.cancel)
        XCTAssertFalse(caps.outputs.approve)
    }

    func testMismatchForcesWritesOff() {
        let caps = HermesCapabilities.effective(
            verified: .contractBaseline, identityState: .mismatch)
        XCTAssertTrue(caps.requests.read)
        XCTAssertFalse(caps.requests.create)
        XCTAssertFalse(caps.requests.archive)
        XCTAssertFalse(caps.execution.stop)
        XCTAssertFalse(caps.outputs.list)
        XCTAssertFalse(caps.push.subscribe)
    }

    // MARK: - Native write request construction

    func testWriteRequestUsesPostRouteAndBridgeTokenHeader() throws {
        let taskID = "task-42"
        let paths = [
            BridgeWriteRoute.create,
            BridgeWriteRoute.comment(taskID: taskID),
            BridgeWriteRoute.hold(taskID: taskID),
            BridgeWriteRoute.unblock(taskID: taskID),
            BridgeWriteRoute.assign(taskID: taskID),
            BridgeWriteRoute.withdraw(taskID: taskID),
            BridgeWriteRoute.stop(taskID: taskID),
        ]

        for path in paths {
            let request = try BridgeClient.makeWriteRequest(
                baseURLString: "https://bridge.example.test",
                path: path,
                token: "  device-token  ",
                body: [:])
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://bridge.example.test\(path)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Bridge-Token"), "device-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        }
    }

    func testCreateRequestCarriesClientGeneratedIdempotencyKey() throws {
        let key = "ios-submission-\(UUID().uuidString)"
        let request = try BridgeClient.makeWriteRequest(
            baseURLString: "https://bridge.example.test",
            path: BridgeWriteRoute.create,
            token: "device-token",
            body: [
                "title": "Prepare release",
                "assignee": "forge",
                "tenant": "mobile",
                "idempotency_key": key,
            ])
        let body = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])

        XCTAssertEqual(request.url?.path, "/api/tasks")
        XCTAssertEqual(json["idempotency_key"], key)
        XCTAssertEqual(json["title"], "Prepare release")
        XCTAssertEqual(json["assignee"], "forge")
    }

    func testWriteRequestRequiresToken() {
        XCTAssertThrowsError(try BridgeClient.makeWriteRequest(
            baseURLString: "https://bridge.example.test",
            path: BridgeWriteRoute.create,
            token: "  ",
            body: [:]))
    }

    func testApproveAndResumeIsCommentThenUnblock() {
        XCTAssertEqual(
            BridgeWriteRoute.approveAndResume(taskID: "task-42"),
            [
                "/api/tasks/task-42/comment",
                "/api/tasks/task-42/unblock",
            ])
    }

    // MARK: - Write access gate and supported verbs

    func testWriteGateRequiresLiveVerifiedEnvironmentAndCapability() {
        let full = HermesCapabilities.contractBaseline
        let source = DataSource.environment(id: "env-a")

        for action in NativeWriteAction.allCases {
            XCTAssertTrue(NativeWriteGate.allows(
                action, source: source, connection: .live,
                identityState: .verified, capabilities: full))
            XCTAssertFalse(NativeWriteGate.allows(
                action, source: source, connection: .live,
                identityState: .unverified, capabilities: full))
            XCTAssertFalse(NativeWriteGate.allows(
                action, source: source, connection: .live,
                identityState: .mismatch, capabilities: full))
            XCTAssertFalse(NativeWriteGate.allows(
                action, source: source, connection: .cached,
                identityState: .verified, capabilities: full))
            XCTAssertFalse(NativeWriteGate.allows(
                action, source: .demo, connection: .live,
                identityState: .verified, capabilities: full))
        }

        var readPosture = full
        readPosture.requests.create = false
        XCTAssertFalse(NativeWriteGate.allows(
            .create, source: source, connection: .live,
            identityState: .verified, capabilities: readPosture))
    }

    func testNativeWriteSurfaceHasNoCancelOrCompleteEndpoint() {
        let taskID = "task-42"
        let routes = BridgeWriteRoute.all(taskID: taskID)
        let actionLabels = NativeWriteAction.allCases.map { $0.label.lowercased() }

        XCTAssertEqual(routes, [
            "/api/tasks",
            "/api/tasks/task-42/comment",
            "/api/tasks/task-42/block",
            "/api/tasks/task-42/unblock",
            "/api/tasks/task-42/assign",
            "/api/tasks/task-42/archive",
            "/api/tasks/task-42/stop",
            "/api/tasks/task-42/approve",
            "/api/tasks/task-42/send-back",
        ])
        XCTAssertFalse(routes.contains { $0.contains("/cancel") || $0.contains("/complete") })
        XCTAssertFalse(actionLabels.contains { $0.contains("cancel") || $0.contains("complete") })
        XCTAssertEqual(
            BridgeWriteRoute.approveAndResume(taskID: taskID),
            [BridgeWriteRoute.comment(taskID: taskID), BridgeWriteRoute.unblock(taskID: taskID)])
    }

    // MARK: - Phase 5 Increment 3 read routes and response mapping

    func testReadRouteBuildersEncodeIdsAndPaginationCursors() {
        XCTAssertEqual(BridgeReadRoute.task("task / one"), "/api/task/task%20%2F%20one")
        XCTAssertEqual(BridgeReadRoute.runs("t1"), "/api/task/t1/runs")
        XCTAssertEqual(BridgeReadRoute.comments("t1"), "/api/task/t1/comments")
        XCTAssertEqual(
            BridgeReadRoute.taskEvents("t1", limit: 25, before: "900"),
            "/api/task/t1/events?limit=25&before=900")
        XCTAssertEqual(
            BridgeReadRoute.boardEvents(limit: 50, before: "700"),
            "/api/events?limit=50&before=700")
        XCTAssertEqual(
            BridgeReadRoute.boardOutputs(limit: 100, before: "next:cursor"),
            "/api/outputs?limit=100&before=next%3Acursor")
        XCTAssertEqual(BridgeReadRoute.taskOutputs("t1"), "/api/task/t1/outputs")
        XCTAssertEqual(
            BridgeReadRoute.outputContent("t1", outputID: "output/2"),
            "/api/task/t1/outputs/output%2F2")
        XCTAssertEqual(BridgeReadRoute.agents, "/api/agents")
    }

    func testTaskDetailResponseMapsTaskFieldsAndRelations() throws {
        let payload: [String: Any] = [
            "ok": true,
            "task": [
                "id": "task-1",
                "title": "Prepare release",
                "status": "review",
                "assignee": "forge",
                "created_at": "2026-12-01T10:00:00Z",
                "result": "Release notes drafted.",
                "priority": "high",
            ],
            "parents": ["parent-1"],
            "children": ["child-1"],
            "comment_count": 2,
            "run_count": 3,
        ]
        let detail = try XCTUnwrap(BridgeClient.mapTaskDetailResponse(statusCode: 200, payload: payload))
        XCTAssertEqual(detail.request.id, "task-1")
        XCTAssertEqual(detail.request.status, .review)
        XCTAssertEqual(detail.parents, ["parent-1"])
        XCTAssertEqual(detail.children, ["child-1"])
        XCTAssertEqual(detail.result, "Release notes drafted.")
        XCTAssertEqual(detail.taskFields.first(where: { $0.label == "Priority" })?.value, "high")
        XCTAssertEqual(detail.commentCount, 2)
        XCTAssertEqual(detail.runCount, 3)
    }

    func testTaskAndTaskOutput404ResponsesMeanNotFound() throws {
        XCTAssertNil(try BridgeClient.mapTaskDetailResponse(statusCode: 404, payload: ["error": "not found"]))
        XCTAssertNil(try BridgeClient.mapTaskOutputsResponse(
            statusCode: 404,
            payload: ["error": "not found"],
            taskID: "task-404",
            request: nil,
            runs: []))
    }

    func testBoardAndTaskEventResponseMappingPreservesCursorAndPayload() throws {
        let board = try BridgeClient.mapBoardEventsResponse(payload: [
            "ok": true,
            "events": [[
                "id": "44",
                "task_id": "task-44",
                "task_title": "Review deployment",
                "task_status": "blocked",
                "event_type": "blocked",
                "message": "Review is needed.",
                "payload": ["reason": "review-required: check"],
                "created_at": "2026-12-01T10:00:00Z",
            ]],
            "next_before": "40",
        ])
        XCTAssertEqual(board.nextBefore, "40")
        XCTAssertEqual(board.events.first?.eventId, 44)
        XCTAssertEqual(board.events.first?.taskTitle, "Review deployment")
        XCTAssertEqual(board.events.first?.payloadText, #"{"reason":"review-required: check"}"#)

        let taskPage = try BridgeClient.mapTaskEventsResponse(payload: [
            "ok": true,
            "events": [[
                "id": 30,
                "type": "comment",
                "actor": "forge",
                "message": "Added context.",
                "created_at": "2026-12-01T09:00:00Z",
            ]],
            "next_before": "29",
        ], taskID: "task-1")
        XCTAssertEqual(taskPage.events.first?.taskId, "task-1")
        XCTAssertEqual(taskPage.events.first?.eventId, 30)
        XCTAssertEqual(taskPage.nextBefore, "29")
    }

    func testBoardOutputResponseMapsAvailabilityAndNeverApproves() throws {
        let request = HermesRequest(
            id: "task-1",
            title: "Prepare release",
            body: "",
            status: .done,
            assignee: "forge",
            tenant: "default",
            createdAt: "")
        let payload: [String: Any] = [
            "ok": true,
            "outputs": [[
                "id": "out-1",
                "task_id": "task-1",
                "run_id": "run-1",
                "title": "release.txt",
                "kind": "text",
                "content_type": "text/plain",
                "created_at": "2026-12-01T10:00:00Z",
                "available": false,
                "size": 40,
            ]],
            "next_before": "cursor-2",
        ]
        let page = try BridgeClient.mapBoardOutputsResponse(
            statusCode: 200,
            payload: payload,
            tasks: [request],
            runsByTask: [:])
        XCTAssertEqual(page.nextBefore, "cursor-2")
        XCTAssertEqual(page.outputs.count, 1)
        XCTAssertEqual(page.outputs[0].taskId, "task-1")
        XCTAssertEqual(page.outputs[0].status, .ready)
        XCTAssertFalse(page.outputs[0].available)
    }

    func testOutputContentMapsMetadataAndTruncationAndHandlesMissingFile() throws {
        let content = try BridgeClient.mapOutputContentResponse(statusCode: 200, payload: [
            "ok": true,
            "content": "long content",
            "preview": "short",
            "truncated": true,
            "preview_truncated": false,
            "metadata_only": false,
        ])
        XCTAssertEqual(content.content, "long content")
        XCTAssertEqual(content.preview, "short")
        XCTAssertTrue(content.truncated)
        XCTAssertFalse(content.previewTruncated)
        XCTAssertFalse(content.metadataOnly)
        XCTAssertFalse(content.missing)

        let metadata = try BridgeClient.mapOutputContentResponse(statusCode: 200, payload: [
            "ok": true,
            "content": NSNull(),
            "preview": NSNull(),
            "truncated": false,
            "preview_truncated": false,
            "metadata_only": true,
        ])
        XCTAssertTrue(metadata.metadataOnly)
        XCTAssertNil(metadata.content)

        let missing = try BridgeClient.mapOutputContentResponse(statusCode: 410, payload: nil)
        XCTAssertTrue(missing.missing)
        XCTAssertThrowsError(try BridgeClient.mapOutputContentResponse(statusCode: 404, payload: ["error": "refused"])) { error in
            guard let bridgeError = error as? BridgeError,
                  case BridgeError.http(status: 404, _) = bridgeError else {
                return XCTFail("Expected the bridge's HTTP 404 refusal to remain visible.")
            }
        }
    }

    // MARK: - In-app notification derivation and per-environment cursors

    func testNotificationDerivationIncludesTerminalFailuresAndReviewRequiredOnly() {
        let events = [
            boardEvent(1, "completed"),
            boardEvent(2, "gave_up"),
            boardEvent(3, "worker_lost"),
            boardEvent(4, "protocol_violation"),
            boardEvent(5, "blocked", message: "Waiting on a decision."),
            boardEvent(6, "blocked", payloadText: #"{"reason":"review-required: approve deployment"}"#),
            boardEvent(7, "crashed"),
            boardEvent(8, "heartbeat"),
            boardEvent(9, "rate_limited"),
            boardEvent(10, "worker_started"),
        ]
        let notifications = deriveNotifications(events: events)
        XCTAssertEqual(notifications.map(\.notificationClass), [
            .completed, .failed, .failed, .failed, .blocked, .approvalRequired,
        ])
        XCTAssertFalse(notifications.contains { $0.eventId == 7 })
        XCTAssertEqual(countUnread(notifications: notifications, cursor: 3), 3)
        XCTAssertEqual(countUnread(notifications: notifications, cursor: nil), 0)
    }

    func testNotificationCursorIsScopedPerEnvironmentAndDemo() {
        let suite = "MissionControlTests.Notifications.\(UUID().uuidString)"
        let defaults = InMemoryDefaults.isolated()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NotificationCursorStore(defaults: defaults)

        XCTAssertNil(store.read(scope: "environment-a"))
        store.write(eventId: 42, scope: "environment-a")
        XCTAssertEqual(store.read(scope: "environment-a"), 42)
        XCTAssertNil(store.read(scope: "environment-b"))
        XCTAssertNil(store.read(scope: "demo"))
        store.write(eventId: 9, scope: "environment-b")
        XCTAssertEqual(store.read(scope: "environment-b"), 9)
        XCTAssertEqual(store.read(scope: "environment-a"), 42)
    }

    func testDemoBoardProvidesDetailOutputsAndNotificationParity() {
        XCTAssertNotNil(DemoBoard.taskDetail(id: "demo-1042"))
        XCTAssertFalse(DemoBoard.runs(for: "demo-1042").isEmpty)
        XCTAssertEqual(DemoBoard.taskOutputs(for: "demo-1042").count, 1)
        let demoNotifications = deriveNotifications(events: DemoBoard.boardEvents)
        XCTAssertTrue(demoNotifications.contains { $0.notificationClass == .completed })
        XCTAssertTrue(demoNotifications.contains { $0.notificationClass == .failed })
        XCTAssertFalse(demoNotifications.contains { $0.eventId == 116 })
        XCTAssertTrue(DemoBoard.outputContent(taskID: "demo-1042", outputID: "demo-output-1").content != nil)
        XCTAssertTrue(DemoBoard.outputContent(taskID: "demo-1039", outputID: "demo-output-3").missing)
    }

    private func boardEvent(
        _ id: Int,
        _ type: String,
        message: String = "",
        payloadText: String = ""
    ) -> HermesBoardEvent {
        HermesBoardEvent(
            eventId: id,
            taskId: "task-\(id)",
            taskTitle: "Task \(id)",
            taskStatus: "running",
            type: type,
            actor: "agent",
            message: message,
            createdAt: "2026-12-01T10:00:00Z",
            payloadText: payloadText)
    }
}
