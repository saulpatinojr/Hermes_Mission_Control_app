import Foundation
import XCTest
@testable import MissionControl

final class EventStreamTests: XCTestCase {
    private func fixtureBaseURL(scheme: String = "https") -> String {
        "\(scheme)://\(UUID().uuidString.lowercased()).invalid"
    }

    private func json(_ text: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(text.utf8))
    }

    func testParserDispatchesCRLFMultilineDataAndRetry() {
        var parser = SSEParser()
        let frames = parser.append(
            "\u{FEFF}retry: 1200\r\nid: 9\r\nevent: kanban\r\ndata: {\"first\":\r\ndata: \"value\"}\r\n\r\n")

        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].id, "9")
        XCTAssertEqual(frames[0].event, "kanban")
        XCTAssertEqual(frames[0].data, "{\"first\":\n\"value\"}")
        XCTAssertEqual(frames[0].retryMilliseconds, 1200)
        XCTAssertEqual(parser.retryIntervalMilliseconds, 1200)
    }

    func testParserHandlesSplitUTF8LFCommentsAndUnknownFields() {
        var parser = SSEParser()
        let bytes = Data("unknown: ignored\n: heartbeat 10\ndata: café\n\n".utf8)
        var frames: [SSEFrame] = []
        for byte in bytes {
            frames.append(contentsOf: parser.append(Data([byte])))
        }

        XCTAssertEqual(frames, [SSEFrame(id: nil, event: nil, data: "café", retryMilliseconds: nil)])
    }

    func testParserCountsBridgeHeartbeatCommentsWithoutEmittingFrames() {
        var parser = SSEParser()
        let frames = parser.append(": heartbeat 10\n\n: heartbeat 11\r\n\r\n: keepalive\n\ndata: café\n\n")

        XCTAssertEqual(frames, [SSEFrame(id: nil, event: nil, data: "café", retryMilliseconds: nil)])
        XCTAssertEqual(parser.heartbeatCommentCount, 2)
    }

    func testParserCountsHeartbeatCommentsFedByteByByte() {
        var parser = SSEParser()
        var frames: [SSEFrame] = []
        for byte in Data(": heartbeat 42\n\n".utf8) {
            frames.append(contentsOf: parser.append(Data([byte])))
        }

        XCTAssertTrue(frames.isEmpty)
        XCTAssertEqual(parser.heartbeatCommentCount, 1)
    }

    func testParserWaitsForBlankLineAndIgnoresGarbage() {
        var parser = SSEParser()
        XCTAssertTrue(parser.append("data: first\n").isEmpty)
        XCTAssertTrue(parser.append("not a field\n").isEmpty)
        XCTAssertEqual(
            parser.append("\n"),
            [SSEFrame(id: nil, event: nil, data: "first", retryMilliseconds: nil)])
        let malformedDataFrame = parser.append("data: {bad\n\n")
        XCTAssertEqual(malformedDataFrame.count, 1)
        XCTAssertEqual(malformedDataFrame.first?.data, "{bad")
    }

    func testParserCarriesEventIDAcrossFramesAndIgnoresInvalidRetry() {
        var parser = SSEParser()
        let frames = parser.append("id: 4\nretry: soon\ndata: one\n\ndata: two\n\n")
        XCTAssertEqual(frames.map(\.id), ["4", "4"])
        XCTAssertEqual(frames.map(\.data), ["one", "two"])
        XCTAssertNil(parser.retryIntervalMilliseconds)
    }

    func testRequestBuilderUsesHeaderOnlyTokenAndOptionalResumeCursor() throws {
        let token = UUID().uuidString
        let withoutCursor = try EventStreamRequestBuilder.makeStreamRequest(
            baseURLString: fixtureBaseURL(),
            token: token,
            cursor: nil)
        XCTAssertEqual(withoutCursor.httpMethod, "GET")
        XCTAssertEqual(withoutCursor.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(withoutCursor.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
        XCTAssertEqual(withoutCursor.value(forHTTPHeaderField: "X-Bridge-Token"), token)
        XCTAssertNil(withoutCursor.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(try XCTUnwrap(withoutCursor.url).path, EventStreamRoute.stream)
        XCTAssertNil(withoutCursor.value(forHTTPHeaderField: "Last-Event-ID"))
        XCTAssertFalse(withoutCursor.url?.absoluteString.contains(token) ?? true)
        XCTAssertFalse(URLComponents(url: try XCTUnwrap(withoutCursor.url), resolvingAgainstBaseURL: false)?
            .queryItems?.contains(where: { $0.name == "token" }) ?? false)

        let cursor = EventStreamCursor(
            seq: 27,
            streamId: "0123456789abcdef",
            bridgeIdentityId: "environment",
            updatedAt: "saved")
        let resumed = try EventStreamRequestBuilder.makeStreamRequest(
            baseURLString: fixtureBaseURL(),
            token: token,
            cursor: cursor)
        XCTAssertEqual(resumed.value(forHTTPHeaderField: "Last-Event-ID"), "27")
        let items = try XCTUnwrap(URLComponents(url: try XCTUnwrap(resumed.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first(where: { $0.name == "stream_id" })?.value, cursor.streamId)
        XCTAssertFalse(resumed.url?.absoluteString.contains(token) ?? true)
        let initialItems = URLComponents(
            url: try XCTUnwrap(withoutCursor.url),
            resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertFalse(initialItems.contains(where: { $0.name == "stream_id" }))
    }

    func testRequestBuilderRejectsRemoteHTTPAndBlankToken() {
        XCTAssertThrowsError(try EventStreamRequestBuilder.makeStreamRequest(
            baseURLString: fixtureBaseURL(scheme: "http"),
            token: UUID().uuidString,
            cursor: nil))
        XCTAssertThrowsError(try EventStreamRequestBuilder.makeStreamRequest(
            baseURLString: fixtureBaseURL(),
            token: "  ",
            cursor: nil))
    }

    func testDecoderReadsHelloAndSnapshotRequired() throws {
        let hello = SSEFrame(
            id: nil,
            event: "hello",
            data: #"{"ok":true,"stream_id":"0123456789abcdef","oldest_seq":1,"head_seq":8,"buffer":5000,"after":7}"#,
            retryMilliseconds: nil)
        XCTAssertEqual(try EventStreamFrameDecoder.decode(hello), .hello(EventStreamHello(
            streamId: "0123456789abcdef",
            oldestSeq: 1,
            headSeq: 8,
            buffer: 5000,
            after: 7)))
        XCTAssertEqual(try EventStreamFrameDecoder.decode(SSEFrame(
            id: nil,
            event: "snapshot_required",
            data: "",
            retryMilliseconds: nil)), .snapshotRequired)
    }

    func testDecoderReadsHeartbeatNullTaskAndRawTextPayload() throws {
        let heartbeat = SSEFrame(
            id: "8",
            event: "kanban",
            data: #"{"seq":8,"stream_id":"0123456789abcdef","kind":"heartbeat","task_id":null,"run_id":null,"created_at":1796864107,"payload":null,"task":null}"#,
            retryMilliseconds: nil)
        guard case .heartbeat(let heartbeatEvent) = try EventStreamFrameDecoder.decode(heartbeat) else {
            return XCTFail("Expected a heartbeat record.")
        }
        XCTAssertEqual(heartbeatEvent.seq, 8)
        XCTAssertNil(heartbeatEvent.task)
        XCTAssertNil(heartbeatEvent.payload)

        let blocked = SSEFrame(
            id: "9",
            event: "kanban",
            data: #"{"seq":9,"stream_id":"0123456789abcdef","kind":"blocked","task_id":"task-1","created_at":1796864108,"payload":"owner note","task":null}"#,
            retryMilliseconds: nil)
        guard case .event(let event) = try EventStreamFrameDecoder.decode(blocked) else {
            return XCTFail("Expected a kanban record.")
        }
        XCTAssertEqual(event.taskId, "task-1")
        XCTAssertEqual(event.payload, .rawText("owner note"))
        XCTAssertNil(event.task)
    }

    func testDecoderKeepsStructuredPayloadAndRejectsMalformedFrames() throws {
        let frame = SSEFrame(
            id: "10",
            event: "kanban",
            data: #"{"seq":10,"stream_id":"0123456789abcdef","kind":"ready","created_at":1796864109,"payload":{"source":"board"},"task":{"id":"task-2","title":"Check board","status":"ready","assignee":"storm","tenant":"default","created_at":"2026-01-01T00:00:00Z"}}"#,
            retryMilliseconds: nil)
        guard case .event(let event) = try EventStreamFrameDecoder.decode(frame) else {
            return XCTFail("Expected a kanban record.")
        }
        XCTAssertEqual(event.payload, .json(#"{"source":"board"}"#))
        XCTAssertEqual(event.task?.id, "task-2")
        XCTAssertEqual(event.task?.status, "ready")

        XCTAssertThrowsError(try EventStreamFrameDecoder.decode(SSEFrame(
            id: "1",
            event: "kanban",
            data: "{broken",
            retryMilliseconds: nil)))
        XCTAssertThrowsError(try EventStreamFrameDecoder.decode(SSEFrame(
            id: "11",
            event: "kanban",
            data: #"{"seq":12,"stream_id":"0123456789abcdef","kind":"ready","created_at":1}"#,
            retryMilliseconds: nil)))
    }

    func testSnapshotMapperUsesExistingTaskAndAgentMappers() throws {
        let payload = try json(#"""
        {
          "ok":true,
          "stream_id":"0123456789abcdef",
          "seq":12,
          "oldest_seq":1,
          "head_seq":12,
          "buffer":5000,
          "board":{"tasks":[{"id":"task-1","title":"Review","status":"running","assignee":"storm","tenant":"default","created_at":"2026-01-01T00:00:00Z"}]},
          "agents":[{"profile":{"name":"storm","role":"Cloud architect"},"runs":3,"done":1,"failed":0,"last_active":1796864107}]
        }
        """#)
        let snapshot = try BridgeClient.mapSpineSnapshotResponse(payload)
        XCTAssertEqual(snapshot.seq, 12)
        XCTAssertEqual(snapshot.tasks.first?.id, "task-1")
        XCTAssertEqual(snapshot.tasks.first?.status, .running)
        XCTAssertEqual(snapshot.agents.first?.name, "storm")
        XCTAssertEqual(snapshot.agents.first?.runCount, 3)
    }

    func testCursorStoreIsPerEnvironmentAndRoundTrips() throws {
        let suite = "EventStreamTests.\(UUID().uuidString)"
        let defaults = InMemoryDefaults.isolated()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = EventStreamCursorStore(defaults: defaults)
        let first = EventStreamCursor(
            seq: 31,
            streamId: "0123456789abcdef",
            bridgeIdentityId: "identity-a",
            updatedAt: "2026-01-01T00:00:00Z")
        let second = EventStreamCursor(
            seq: 4,
            streamId: "fedcba9876543210",
            bridgeIdentityId: nil,
            updatedAt: "2026-01-02T00:00:00Z")

        store.save(first, environmentID: "environment-a")
        store.save(second, environmentID: "environment-b")
        XCTAssertEqual(store.load(environmentID: "environment-a", bridgeIdentityID: "identity-a"), first)
        XCTAssertEqual(store.load(environmentID: "environment-b", bridgeIdentityID: nil), second)
        store.clear(environmentID: "environment-a")
        XCTAssertNil(store.load(environmentID: "environment-a", bridgeIdentityID: "identity-a"))
        XCTAssertEqual(store.load(environmentID: "environment-b", bridgeIdentityID: nil), second)
    }

    func testCursorStoreDiscardsIdentityMismatchCorruptionAndNegativeSequence() throws {
        let suite = "EventStreamTests.\(UUID().uuidString)"
        let defaults = InMemoryDefaults.isolated()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = EventStreamCursorStore(defaults: defaults)
        let key = "\(EventStreamCursorStore.keyPrefix):environment-a"
        let cursor = EventStreamCursor(
            seq: 3,
            streamId: "0123456789abcdef",
            bridgeIdentityId: "old-identity",
            updatedAt: "saved")
        store.save(cursor, environmentID: "environment-a")
        XCTAssertNil(store.load(environmentID: "environment-a", bridgeIdentityID: "new-identity"))
        XCTAssertNil(defaults.data(forKey: key))

        defaults.set(Data("not-json".utf8), forKey: key)
        XCTAssertNil(store.load(environmentID: "environment-a", bridgeIdentityID: nil))
        XCTAssertNil(defaults.data(forKey: key))

        let negative = EventStreamCursor(
            seq: -1,
            streamId: "0123456789abcdef",
            bridgeIdentityId: nil,
            updatedAt: "saved")
        defaults.set(try JSONEncoder().encode(negative), forKey: key)
        XCTAssertNil(store.load(environmentID: "environment-a", bridgeIdentityID: nil))
        XCTAssertNil(defaults.data(forKey: key))
    }

    func testSupervisorEligibilityRequiresAnActiveLiveEnvironmentAndFreshHealth() {
        XCTAssertTrue(EventStreamSupervisor.canStart(
            isEnvironment: true,
            tokenPresent: true,
            eventsEnabled: true,
            appActive: true,
            boardLive: true,
            healthReceivedThisRefresh: true,
            identityMismatch: false))
        XCTAssertFalse(EventStreamSupervisor.canStart(
            isEnvironment: false,
            tokenPresent: true,
            eventsEnabled: true,
            appActive: true,
            boardLive: true,
            healthReceivedThisRefresh: true,
            identityMismatch: false))
        XCTAssertFalse(EventStreamSupervisor.canStart(
            isEnvironment: true,
            tokenPresent: true,
            eventsEnabled: true,
            appActive: true,
            boardLive: true,
            healthReceivedThisRefresh: false,
            identityMismatch: false))
        XCTAssertFalse(EventStreamSupervisor.canStart(
            isEnvironment: true,
            tokenPresent: true,
            eventsEnabled: true,
            appActive: true,
            boardLive: true,
            healthReceivedThisRefresh: true,
            identityMismatch: true))
        XCTAssertFalse(EventStreamSupervisor.canStart(
            isEnvironment: true,
            tokenPresent: false,
            eventsEnabled: true,
            appActive: true,
            boardLive: true,
            healthReceivedThisRefresh: true,
            identityMismatch: false))
        XCTAssertFalse(EventStreamSupervisor.canStart(
            isEnvironment: true,
            tokenPresent: true,
            eventsEnabled: false,
            appActive: true,
            boardLive: true,
            healthReceivedThisRefresh: true,
            identityMismatch: false))
        XCTAssertFalse(EventStreamSupervisor.canStart(
            isEnvironment: true,
            tokenPresent: true,
            eventsEnabled: true,
            appActive: false,
            boardLive: true,
            healthReceivedThisRefresh: true,
            identityMismatch: false))
    }

    func testHeartbeatAdvancesSequenceWithoutDirtyingSurfaces() {
        XCTAssertTrue(EventStreamSupervisor.shouldApply(sequence: 11, lastApplied: 10))
        XCTAssertFalse(EventStreamSupervisor.shouldApply(sequence: 10, lastApplied: 10))
        XCTAssertFalse(EventStreamSupervisor.shouldApply(sequence: -1, lastApplied: nil))
        XCTAssertFalse(EventStreamSupervisor.kindRequiresRefetch("heartbeat"))
        XCTAssertTrue(EventStreamSupervisor.dirtySurfaces(
            kind: "heartbeat",
            eventsEnabled: true,
            agentsAlreadyLoaded: true,
            outputsEnabledAndLoaded: true,
            openTaskID: "task-1").isEmpty)
    }

    func testNumericJumpIsAcceptedAndDirtySurfacesAreDeduplicatedBySet() {
        XCTAssertTrue(EventStreamSupervisor.shouldApply(sequence: 30, lastApplied: 12))
        let first = EventStreamSupervisor.dirtySurfaces(
            kind: "blocked",
            eventsEnabled: true,
            agentsAlreadyLoaded: true,
            outputsEnabledAndLoaded: true,
            openTaskID: "task-1")
        let second = EventStreamSupervisor.dirtySurfaces(
            kind: "blocked",
            eventsEnabled: true,
            agentsAlreadyLoaded: true,
            outputsEnabledAndLoaded: true,
            openTaskID: "task-1")
        XCTAssertEqual(first.union(second).count, 5)
        XCTAssertTrue(first.contains(.board))
        XCTAssertTrue(first.contains(.events))
        XCTAssertTrue(first.contains(.taskDetail("task-1")))
    }

    func testResponseClassificationAndBackoffBounds() {
        XCTAssertEqual(EventStreamSupervisor.responseDecision(
            statusCode: 200,
            contentType: "text/event-stream; charset=utf-8"), .accept)
        XCTAssertEqual(EventStreamSupervisor.responseDecision(statusCode: 409, contentType: nil), .resync)
        XCTAssertEqual(EventStreamSupervisor.responseDecision(statusCode: 404, contentType: nil), .unsupported)
        XCTAssertEqual(EventStreamSupervisor.responseDecision(statusCode: 401, contentType: nil), .unauthorized)
        XCTAssertEqual(EventStreamSupervisor.responseDecision(statusCode: 403, contentType: nil), .unauthorized)
        XCTAssertEqual(EventStreamSupervisor.responseDecision(statusCode: 503, contentType: nil), .transient)
        XCTAssertEqual(EventStreamSupervisor.responseDecision(statusCode: 200, contentType: "application/json"), .transient)
        XCTAssertEqual(EventStreamSupervisor.backoffDelay(attempt: 0, randomUnit: 1), 1)
        XCTAssertEqual(EventStreamSupervisor.backoffDelay(attempt: 1, randomUnit: 1), 2)
        XCTAssertEqual(EventStreamSupervisor.backoffDelay(attempt: 20, randomUnit: 1), 30)
        XCTAssertEqual(EventStreamSupervisor.backoffDelay(attempt: 3, randomUnit: -1), 0)
        XCTAssertTrue(EventStreamSupervisor.shouldEnterFallback(transientFailures: 5))
        XCTAssertFalse(EventStreamSupervisor.shouldEnterFallback(transientFailures: 4))
        let lastByte = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(EventStreamSupervisor.livenessDeadlineExceeded(
            lastActivityAt: lastByte,
            now: Date(timeIntervalSince1970: 144)))
        XCTAssertTrue(EventStreamSupervisor.livenessDeadlineExceeded(
            lastActivityAt: lastByte,
            now: Date(timeIntervalSince1970: 145)))
        XCTAssertFalse(EventStreamSupervisor.streamIDsMatch(
            expected: "0123456789abcdef",
            received: "fedcba9876543210"))
        XCTAssertTrue(EventStreamSupervisor.streamIDsMatch(
            expected: "0123456789abcdef",
            received: "0123456789abcdef"))
    }

    func testGenerationGuardAndHumanStatusCopy() {
        XCTAssertTrue(EventStreamSupervisor.isCurrentGeneration(4, current: 4))
        XCTAssertFalse(EventStreamSupervisor.isCurrentGeneration(4, current: 5))
        XCTAssertNil(NativeHumanCopy.eventStreamTitle(.off))
        XCTAssertNil(NativeHumanCopy.eventStreamDetail(.off))
        XCTAssertEqual(NativeHumanCopy.eventStreamTitle(.live), "Live updates connected")
        XCTAssertEqual(NativeHumanCopy.eventStreamDetail(.live), "New changes will appear as they arrive.")
        XCTAssertEqual(NativeHumanCopy.eventStreamTitle(.reconnecting), "Reconnecting…")
        XCTAssertEqual(
            NativeHumanCopy.eventStreamDetail(.reconnecting),
            "Live updates are paused. Reconnecting; showing the latest we have.")
        XCTAssertEqual(NativeHumanCopy.eventStreamTitle(.checkingRegularly), "Checking for changes")
        XCTAssertEqual(
            NativeHumanCopy.eventStreamDetail(.checkingRegularly),
            "Live updates aren't available. We'll check for changes regularly.")
    }

    func testScriptedTransportSeamReturnsStatusAndChunks() async throws {
        let transport = ScriptedEventStreamTransport(
            statusCode: 200,
            contentType: "text/event-stream",
            lines: ["event: hello\n", "data: {}\n\n"])
        let request = try EventStreamRequestBuilder.makeStreamRequest(
            baseURLString: fixtureBaseURL(),
            token: UUID().uuidString,
            cursor: nil)
        let response = try await transport.open(request)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.contentType, "text/event-stream")
        var received = Data()
        for try await chunk in response.chunks {
            received.append(chunk)
        }
        XCTAssertEqual(String(data: received, encoding: .utf8), "event: hello\ndata: {}\n\n")
    }
}

private struct ScriptedEventStreamTransport: EventStreamTransport {
    var statusCode: Int
    var contentType: String?
    var lines: [String]

    func open(_ request: URLRequest) async throws -> EventStreamTransportResponse {
        let liveness = EventStreamLiveness()
        let chunks = AsyncThrowingStream<Data, Error> { continuation in
            for line in lines {
                liveness.recordActivity()
                continuation.yield(Data(line.utf8))
            }
            continuation.finish()
        }
        return EventStreamTransportResponse(
            statusCode: statusCode,
            contentType: contentType,
            chunks: chunks,
            liveness: liveness,
            cancel: {})
    }
}
