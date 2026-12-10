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
}
