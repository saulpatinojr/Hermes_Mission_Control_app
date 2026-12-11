import Foundation
import XCTest
import SwiftUI
@testable import MissionControl

final class RecordedActivityTests: XCTestCase {
    func testWindowFiltersHeartbeatsAndKeepsNoncontiguousSequenceValues() {
        let window = RecordedActivityWindow.derive(
            events: [
                record(22, kind: "completed"),
                record(8, kind: "heartbeat"),
                record(11, kind: "commented")
            ],
            streamId: "stream-a")

        XCTAssertEqual(window.events.map(\.seq), [11, 22])
        XCTAssertEqual(window.worthyMoments.map(\.record.seq), [22])
        XCTAssertEqual(window.moment(at: 0.5)?.record.seq, 11)
    }

    func testThumbSelectsTheEventAtOrBeforeItsPosition() {
        let window = RecordedActivityWindow.derive(
            events: [
                record(10, kind: "blocked"),
                record(40, kind: "completed")
            ],
            streamId: "stream-a")

        XCTAssertEqual(window.sequence(at: 0.5), 25)
        XCTAssertEqual(window.moment(at: 0.5)?.record.seq, 10)
        XCTAssertEqual(window.moment(at: 1)?.record.seq, 40)
    }

    func testLastTaskObservationKeepsLatestRecordedRowOnlyThroughThumb() {
        let window = RecordedActivityWindow.derive(
            events: [
                record(4, kind: "claimed", task: task("task-a", title: "First", status: "queued")),
                record(13, kind: "blocked", task: task("task-a", title: "First", status: "blocked")),
                record(18, kind: "heartbeat", task: task("task-b", title: "Second", status: "running")),
                record(21, kind: "commented", task: task("task-b", title: "Second", status: "running"))
            ],
            streamId: "stream-a")

        let tasks = window.lastRecordedTasks(at: window.fraction(for: 13))
        XCTAssertEqual(tasks.map(\.id), ["task-a"])
        XCTAssertEqual(tasks.first?.status, "blocked")
        XCTAssertEqual(tasks.first?.sequence, 13)

        let afterHeartbeat = window.lastRecordedTasks(at: window.fraction(for: 18))
        XCTAssertEqual(afterHeartbeat.map(\.id), ["task-a", "task-b"])
        XCTAssertEqual(afterHeartbeat.last?.sequence, 18)
    }

    func testEmptyAndSingleEventWindowsAreSafe() {
        let empty = RecordedActivityWindow.derive(
            events: [record(9, kind: "heartbeat")],
            streamId: "stream-a")
        XCTAssertTrue(empty.events.isEmpty)
        XCTAssertEqual(empty.records.count, 1)
        XCTAssertEqual(empty.sequence(at: 0.5), 9)
        XCTAssertNil(empty.moment(at: 0.5))
        XCTAssertTrue(empty.lastRecordedTasks(at: 0.5).isEmpty)

        let single = RecordedActivityWindow.derive(
            events: [record(17, kind: "completed")],
            streamId: "stream-a")
        XCTAssertEqual(single.sequence(at: 0), 17)
        XCTAssertEqual(single.sequence(at: 1), 17)
        XCTAssertEqual(single.moment(at: 0.4)?.record.seq, 17)
        XCTAssertEqual(single.fraction(for: 17), 0)
    }

    func testWorthyMomentKindsMatchRecordedNotificationCategories() {
        XCTAssertEqual(RecordedActivityMoment.notificationClass(for: record(1, kind: "completed")), .completed)
        XCTAssertEqual(RecordedActivityMoment.notificationClass(for: record(2, kind: "blocked")), .blocked)
        XCTAssertEqual(
            RecordedActivityMoment.notificationClass(
                for: record(3, kind: "blocked", payload: .rawText("review-required: check"))),
            .approvalRequired)
        XCTAssertEqual(
            RecordedActivityMoment.notificationClass(for: record(4, kind: "worker_lost")),
            .failed)
        XCTAssertNil(RecordedActivityMoment.notificationClass(for: record(5, kind: "heartbeat")))
    }

    func testHTTPFailureClassificationForRecentWindow() {
        XCTAssertEqual(RecordedActivityFailure.classify(statusCode: 409), .historyExpired)
        XCTAssertEqual(RecordedActivityFailure.classify(statusCode: 404), .unsupported)
        XCTAssertEqual(RecordedActivityFailure.classify(statusCode: 401), .unauthorized)
        XCTAssertEqual(RecordedActivityFailure.classify(statusCode: 503), .transient)
    }

    func testEventsRequestUsesHeaderOnlyAuthenticationAndClampsQuery() throws {
        let authMarker = "fixture-auth-marker"
        let request = try BridgeClient.makeSpineEventsRequest(
            baseURLString: "https://bridge.invalid",
            token: authMarker,
            after: 37,
            limit: 5_000,
            streamID: "stream /one")

        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Bridge-Token"), authMarker)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertFalse(request.url?.absoluteString.contains(authMarker) ?? true)
        let url = try XCTUnwrap(request.url)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["after"], "37")
        XCTAssertEqual(query["limit"], "1000")
        XCTAssertEqual(query["stream_id"]?.replacingOccurrences(of: "+", with: " "), "stream /one")
    }

    func testEventsResponseDecodesHeartbeatNullTaskAndRawTextPayload() throws {
        let payload: [String: Any] = [
            "ok": true,
            "stream_id": "stream-a",
            "oldest_seq": 1,
            "head_seq": 9,
            "buffer": 5_000,
            "next_after": 9,
            "has_more": false,
            "events": [
                [
                    "seq": 2,
                    "stream_id": "stream-a",
                    "kind": "heartbeat",
                    "task_id": NSNull(),
                    "run_id": NSNull(),
                    "created_at": 1_796_864_107,
                    "payload": NSNull(),
                    "task": NSNull()
                ],
                [
                    "seq": 9,
                    "stream_id": "stream-a",
                    "kind": "commented",
                    "task_id": "task-a",
                    "run_id": NSNull(),
                    "created_at": 1_796_864_108,
                    "payload": "plain recorded text",
                    "task": NSNull()
                ]
            ]
        ]

        let page = try BridgeClient.mapSpineEventsResponse(payload)
        XCTAssertEqual(page.events.map(\.seq), [2, 9])
        XCTAssertEqual(page.events.first?.kind, "heartbeat")
        XCTAssertNil(page.events.first?.task)
        XCTAssertEqual(page.events.last?.payload, .rawText("plain recorded text"))
        XCTAssertEqual(page.nextAfter, 9)
        XCTAssertFalse(page.hasMore)
    }

    func testAdaptiveShellChoosesCompactForUnknownAndCompactSizeClasses() {
        XCTAssertEqual(RootShellMode.select(for: nil), .compact)
        XCTAssertEqual(RootShellMode.select(for: .compact), .compact)
        XCTAssertEqual(RootShellMode.select(for: .regular), .regular)
    }

    private func record(
        _ sequence: Int64,
        kind: String,
        task: EventStreamTaskObservation? = nil,
        payload: EventStreamPayload? = nil
    ) -> EventStreamRecord {
        EventStreamRecord(
            seq: sequence,
            streamId: "stream-a",
            kind: kind,
            taskId: task?.id,
            runId: nil,
            createdAt: 1_796_864_107 + sequence,
            payload: payload,
            task: task)
    }

    private func task(_ id: String, title: String, status: String) -> EventStreamTaskObservation {
        EventStreamTaskObservation(
            id: id,
            title: title,
            status: status,
            assignee: nil,
            tenant: nil,
            createdAt: nil)
    }
}
