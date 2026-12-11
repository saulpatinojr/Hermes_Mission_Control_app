import XCTest
@testable import MissionControl

final class NativeLocalFeaturesTests: XCTestCase {
    func testFeaturePreferencesDefaultOff() throws {
        let (store, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(
            store.preferences(environmentID: "environment-a"),
            NativeLocalFeaturePreferences(
                frequentlyOpenedEnabled: false,
                soundsEnabled: false))
        XCTAssertEqual(
            store.preferences(environmentID: "environment-b"),
            NativeLocalFeaturePreferences(
                frequentlyOpenedEnabled: false,
                soundsEnabled: false))
    }

    func testDemoHasNoLocalFeatureScope() {
        XCTAssertNil(NativeLocalFeatureScope.environmentID(for: .demo))
        XCTAssertEqual(
            NativeLocalFeatureScope.environmentID(for: .environment(id: "environment-a")),
            "environment-a")
    }

    func testFocusIsNotRecordedWhileFrequentlyOpenedIsOff() throws {
        let (store, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        store.recordFocus(
            .task("task-a"),
            environmentID: "environment-a",
            at: "2025-01-01T00:00:00Z")

        XCTAssertTrue(store.records(environmentID: "environment-a").isEmpty)
        XCTAssertNil(defaults.data(
            forKey: NativeLocalFeatureStore.focusHistoryKey(environmentID: "environment-a")))
    }

    func testFocusHistoryIsIsolatedByEnvironment() throws {
        let (store, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        store.setFrequentlyOpenedEnabled(true, environmentID: "environment-a")

        store.recordFocus(
            .task("task-a"),
            environmentID: "environment-a",
            at: "2025-01-01T00:00:00Z")
        store.recordFocus(
            .task("task-a"),
            environmentID: "environment-a",
            at: "2025-01-02T00:00:00Z")
        store.recordFocus(
            .task("task-a"),
            environmentID: "environment-b",
            at: "2025-01-03T00:00:00Z")
        XCTAssertTrue(store.records(environmentID: "environment-b").isEmpty)
        XCTAssertFalse(store.preferences(environmentID: "environment-b").frequentlyOpenedEnabled)

        store.setFrequentlyOpenedEnabled(true, environmentID: "environment-b")
        store.recordFocus(
            .task("task-a"),
            environmentID: "environment-b",
            at: "2025-01-04T00:00:00Z")

        XCTAssertEqual(store.records(environmentID: "environment-a")["task:task-a"]?.count, 2)
        XCTAssertEqual(
            store.records(environmentID: "environment-a")["task:task-a"]?.lastFocusedAt,
            "2025-01-02T00:00:00Z")
        XCTAssertEqual(store.records(environmentID: "environment-b")["task:task-a"]?.count, 1)
        XCTAssertEqual(
            store.records(environmentID: "environment-b")["task:task-a"]?.lastFocusedAt,
            "2025-01-04T00:00:00Z")
    }

    func testTurnOffAndForgetDisablesBothAndRemovesEveryEnvironmentHistory() throws {
        let (store, defaults, suiteName) = try isolatedStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        for environmentID in ["environment-a", "environment-b"] {
            store.setFrequentlyOpenedEnabled(true, environmentID: environmentID)
            store.recordFocus(
                .desk("agent-a"),
                environmentID: environmentID,
                at: "2025-01-01T00:00:00Z")
        }
        store.setSoundsEnabled(true)

        store.turnOffAndForget()

        for environmentID in ["environment-a", "environment-b"] {
            XCTAssertFalse(store.preferences(environmentID: environmentID).frequentlyOpenedEnabled)
            XCTAssertTrue(store.records(environmentID: environmentID).isEmpty)
            XCTAssertNil(defaults.object(
                forKey: NativeLocalFeatureStore.frequentlyOpenedPreferenceKey(
                    environmentID: environmentID)))
            XCTAssertNil(defaults.object(
                forKey: NativeLocalFeatureStore.focusHistoryKey(environmentID: environmentID)))
        }
        XCTAssertFalse(store.preferences(environmentID: nil).soundsEnabled)
    }

    func testSoundMappingIncludesOnlyFinishedStuckAndApprovalRequiredEvents() {
        XCTAssertEqual(NativeSoundEventMap.cue(for: event(1, type: "completed")), .finished)
        XCTAssertEqual(NativeSoundEventMap.cue(for: event(2, type: "blocked")), .stuck)
        XCTAssertEqual(
            NativeSoundEventMap.cue(for: event(
                3,
                type: "blocked",
                message: "Review-required: confirm this change.")),
            .needsApproval)
        XCTAssertNil(NativeSoundEventMap.cue(for: event(4, type: "heartbeat")))
        XCTAssertNil(NativeSoundEventMap.cue(for: event(5, type: "gave_up")))
    }

    func testUntouchedLongestUsesLoadedEventTimesAndNeverTaskCreationDates() throws {
        let requests = [
            request("old-created", createdAt: "1900-01-01T00:00:00Z"),
            request("recent-created", createdAt: "2099-01-01T00:00:00Z"),
        ]
        let events = [
            event(1, taskID: "old-created", type: "commented", createdAt: "2025-02-01T00:00:00Z"),
            event(2, taskID: "old-created", type: "completed", createdAt: "2025-02-02T00:00:00Z"),
            event(3, taskID: "recent-created", type: "commented", createdAt: "2025-01-01T00:00:00Z"),
        ]

        let longest = NativeUntouchedActivity.longest(
            requests: requests,
            events: events,
            eventsLoaded: true)

        XCTAssertEqual(longest?.request.id, "recent-created")
        XCTAssertEqual(longest?.lastEventAt, "2025-01-01T00:00:00Z")
        XCTAssertNil(NativeUntouchedActivity.longest(
            requests: requests,
            events: [],
            eventsLoaded: true))
        XCTAssertNil(NativeUntouchedActivity.longest(
            requests: requests,
            events: events,
            eventsLoaded: false))
        XCTAssertNil(NativeUntouchedActivity.longest(
            requests: [requests[0]],
            events: [event(
                4,
                taskID: "old-created",
                type: "commented",
                createdAt: "not-a-time")],
            eventsLoaded: true))
    }

    private func isolatedStore() throws -> (NativeLocalFeatureStore, UserDefaults, String) {
        let suiteName = "NativeLocalFeaturesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (NativeLocalFeatureStore(defaults: defaults), defaults, suiteName)
    }

    private func request(_ id: String, createdAt: String) -> HermesRequest {
        HermesRequest(
            id: id,
            title: id,
            body: "",
            status: .running,
            assignee: "agent",
            tenant: "default",
            createdAt: createdAt)
    }

    private func event(
        _ id: Int,
        taskID: String = "task-a",
        type: String,
        message: String = "",
        createdAt: String = "2025-01-01T00:00:00Z"
    ) -> HermesBoardEvent {
        HermesBoardEvent(
            eventId: id,
            taskId: taskID,
            taskTitle: taskID,
            taskStatus: "",
            type: type,
            actor: "",
            message: message,
            createdAt: createdAt,
            payloadText: "")
    }
}
