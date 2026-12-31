import SwiftUI
import XCTest
@testable import MissionControl

final class ReplayTests: XCTestCase {
    private let zone = TimeZone(identifier: "America/Chicago")!
    private let since = ISO8601DateFormatter().date(from: "2026-12-31T13:10:00Z")!
    private let now = ISO8601DateFormatter().date(from: "2026-12-31T15:41:00Z")!

    private func task(_ id: String, _ status: HermesRequestStatus, _ agent: String = "thor") -> HermesRequest {
        HermesRequest(
            id: id, title: "Task \(id)", body: "", status: status, assignee: agent,
            tenant: "default", createdAt: "2026-12-30T15:00:00Z")
    }

    private func event(_ number: Int, _ taskID: String, _ type: String, minute: Int, message: String = "") -> HermesBoardEvent {
        HermesBoardEvent(
            eventId: number, taskId: taskID, taskTitle: "Task \(taskID)", taskStatus: "", type: type,
            actor: "System", message: message, createdAt: String(format: "2026-12-31T14:%02d:00Z", minute), payloadText: "")
    }

    func testTheReplayWalksFromThenToExactlyNow() throws {
        let requests = [
            task("a", .done), task("b", .blocked, "fury"), task("c", .running, "hulk"),
            task("d", .ready), task("e", .todo),
        ]
        let events = [
            event(9, "c", "spawned", minute: 31),
            event(8, "c", "claimed", minute: 30),
            event(7, "b", "blocked", minute: 20, message: "review-required: Is one page enough?"),
            event(6, "a", "completed", minute: 10),
            event(5, "a", "heartbeat", minute: 5),
            event(4, "e", "created", minute: 2),
            event(4, "e", "created", minute: 2),
            event(3, "gone", "completed", minute: 1),
        ]
        let replay = try XCTUnwrap(Replay.derive(requests: requests, events: events, since: since, now: now))
        XCTAssertEqual(replay.start.map(\.id), ["a", "b", "c", "d"], "The new task wasn’t there yet.")
        XCTAssertEqual(replay.start.map(\.status), [.running, .running, .ready, .ready])
        XCTAssertEqual(replay.steps.map(\.words), [
            "New on the board: Task e",
            "Thor finished: Task a",
            "Fury asked for your review: Task b",
            "Hulk started: Task c",
        ])
        XCTAssertEqual(replay.steps.last?.requests, requests)
        XCTAssertEqual(replay.steps[1].agent, "thor")
        XCTAssertEqual(
            replay.summary(now: now, timeZone: zone),
            "4 changes since 7:10 AM. Watch them play in the Office, about 6 seconds.")
    }

    func testALongAbsencePlaysOnlyTheNewestChanges() throws {
        let events = (0..<40).map { event($0, "a", $0.isMultiple(of: 2) ? "claimed" : "unblocked", minute: $0) }
        let requests = [task("a", .ready)]
        let replay = try XCTUnwrap(Replay.derive(requests: requests, events: events, since: since, now: now))
        XCTAssertEqual(replay.total, 40)
        XCTAssertEqual(replay.steps.count, Replay.mostSteps)
        XCTAssertEqual(replay.start.map(\.status), [.ready])
        XCTAssertEqual(replay.steps.last?.requests, requests)
        XCTAssertTrue(replay.summary(now: now, timeZone: zone).contains("Watch the last 14 play"))
    }

    func testNothingNewMeansNoReplay() {
        let requests = [task("a", .running)]
        XCTAssertNil(Replay.derive(requests: requests, events: [], since: since, now: now))
        XCTAssertNil(Replay.derive(
            requests: requests, events: [event(1, "a", "claimed", minute: 1)], since: now, now: now))
        XCTAssertNil(Replay.derive(
            requests: requests, events: [event(1, "a", "heartbeat", minute: 1)], since: since, now: now))
    }

    func testAShortLookAwayIsNotAway() throws {
        let suite = "ReplayTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LastLookStore(defaults: defaults)
        XCTAssertNil(store.comeBack(at: now))
        store.leave(at: since)
        XCTAssertNil(store.comeBack(at: since.addingTimeInterval(60)))
        XCTAssertEqual(store.comeBack(at: now), since)
    }

    @MainActor
    func testTheReplayDraws() throws {
        let replay = try XCTUnwrap(Replay.derive(
            requests: [task("a", .done)],
            events: [event(1, "a", "completed", minute: 1)], since: since, now: now))
        let view = ReplayView(replay: replay).environmentObject(AppState())
        let renderer = ImageRenderer(content: view.frame(width: 393, height: 852))
        XCTAssertNotNil(renderer.uiImage)
        XCTAssertNotNil(ImageRenderer(content: ReplayCard(replay: replay) {}.frame(width: 365)).uiImage)
    }
}
