import XCTest
@testable import MissionControl

final class HumanExperienceTests: XCTestCase {
    func testHumanTimeParsesFractionalPlainISOAndEpochValues() throws {
        let now = try XCTUnwrap(parse("2026-12-10T12:00:00Z"))
        let timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let oneHourAgo = now.addingTimeInterval(-3_600)

        XCTAssertEqual(
            HumanTimeFormatter.label("2026-12-10T11:48:00.250Z", relativeTo: now, timeZone: timeZone),
            "12 minutes ago")
        XCTAssertEqual(
            HumanTimeFormatter.label("2026-12-09T16:03:00Z", relativeTo: now, timeZone: timeZone),
            "yesterday at 4:03 PM")
        XCTAssertEqual(
            HumanTimeFormatter.label(
                String(Int(oneHourAgo.timeIntervalSince1970)),
                relativeTo: now,
                timeZone: timeZone),
            "1 hour ago")
        XCTAssertEqual(
            HumanTimeFormatter.label(
                String(Int(oneHourAgo.timeIntervalSince1970 * 1_000)),
                relativeTo: now,
                timeZone: timeZone),
            "1 hour ago")
        XCTAssertEqual(HumanTimeFormatter.label(""), "time not reported")
        XCTAssertEqual(HumanTimeFormatter.label("not-a-date"), "time not reported")
    }

    func testHumanTimeUsesInjectedLocalTimezoneAndFutureWording() throws {
        let now = try XCTUnwrap(parse("2026-12-10T12:00:00Z"))
        let pacific = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))

        XCTAssertEqual(
            HumanTimeFormatter.label("2026-12-09T16:03:00Z", relativeTo: now, timeZone: pacific),
            "yesterday at 8:03 AM")
        XCTAssertEqual(
            HumanTimeFormatter.label("2026-12-10T12:05:00Z", relativeTo: now, timeZone: pacific),
            "in 5 minutes")
    }

    func testBoardBriefUsesOnlyCurrentTasksAndLoadedCompletionEvents() {
        let tasks = [
            task("blocked", status: .blocked, assignee: "storm"),
            task("review", status: .review, assignee: "cap"),
            task("running", status: .running, assignee: "strategist"),
            task("finished", status: .done, assignee: "loki"),
        ]
        let events = [
            event(15, taskID: "finished", type: "completed"),
            event(14, taskID: "running", type: "heartbeat"),
        ]
        let brief = NativeBoardBrief.derive(
            requests: tasks,
            events: events,
            eventsAvailable: true)

        XCTAssertEqual(brief.needsAttentionCount, 2)
        XCTAssertEqual(brief.runningTasks.map(\.id), ["running"])
        XCTAssertEqual(brief.recentlyFinished.map(\.eventId), [15])
        XCTAssertEqual(brief.loadedEventCount, 2)
        XCTAssertFalse(brief.isAllQuiet)

        XCTAssertTrue(NativeBoardBrief.derive(
            requests: [],
            events: [],
            eventsAvailable: true).isAllQuiet)
        XCTAssertFalse(NativeBoardBrief.derive(
            requests: [],
            events: [event(16, taskID: "lost", type: "worker_lost")],
            eventsAvailable: true).isAllQuiet)
        XCTAssertFalse(NativeBoardBrief.derive(
            requests: [],
            events: [],
            eventsAvailable: false).isAllQuiet)
        XCTAssertEqual(NativeHumanCopy.taskAttentionCopy(1), "1 task needs your attention.")
    }

    func testBoardSearchAndFiltersMatchTitleAssigneeCallsignSourceTeamAndStatus() {
        let tasks = [
            task("Azure architecture", status: .todo, assignee: "storm"),
            task("Security pass", status: .blocked, assignee: "strategist"),
            task("Unknown review", status: .ready, assignee: "external-reviewer"),
        ]

        XCTAssertEqual(
            NativeBoardSearch.filter(tasks, using: BoardTaskFilters(query: "azure-cloud-architect"))
                .map(\.id),
            ["Azure architecture"])
        XCTAssertEqual(
            NativeBoardSearch.filter(tasks, using: BoardTaskFilters(team: .xMen)).map(\.id),
            ["Security pass"])
        XCTAssertEqual(
            NativeBoardSearch.filter(tasks, using: BoardTaskFilters(team: .avengers)).map(\.id),
            ["Azure architecture"])
        XCTAssertEqual(
            NativeBoardSearch.filter(tasks, using: BoardTaskFilters(team: .other)).map(\.id),
            ["Unknown review"])
        XCTAssertEqual(
            NativeBoardSearch.filter(tasks, using: BoardTaskFilters(status: .blocked)).map(\.id),
            ["Security pass"])
        XCTAssertEqual(
            NativeBoardSearch.filter(tasks, using: BoardTaskFilters(assignee: "xavier")).map(\.id),
            ["Security pass"])
        XCTAssertEqual(
            NativeBoardSearch.filter(tasks, using: BoardTaskFilters(query: "Storm")).map(\.id),
            ["Azure architecture"])
        XCTAssertTrue(BoardTaskFilters(query: " ").hasFilters == false)
    }

    func testAgentRecentWorkIncludesLegacyAliasAndLabelsDoneAsBoardSnapshot() {
        let tasks = [
            task("Open legacy", status: .ready, assignee: "strategist", createdAt: "2026-12-08T10:00:00Z"),
            task("Done older", status: .done, assignee: "xavier", createdAt: "2026-12-07T10:00:00Z"),
            task("Done newer", status: .done, assignee: "strategist", createdAt: "2026-12-09T10:00:00Z"),
            task("Archived", status: .archived, assignee: "xavier", createdAt: "2026-12-10T10:00:00Z"),
        ]
        let work = AgentRecentWork.derive(profileName: "xavier", requests: tasks, doneLimit: 1)

        XCTAssertEqual(work.openTasks.map(\.id), ["Open legacy"])
        XCTAssertEqual(work.recentlyDone.map(\.id), ["Done newer"])
        XCTAssertEqual(NativeHumanCopy.agentDisplayName("storm"), "Storm")
    }

    func testShareSummaryUsesProductStatusAndOmitsConnectionSecrets() throws {
        let now = try XCTUnwrap(parse("2026-12-10T12:00:00Z"))
        let timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let tasks = [
            task("Current work", status: .running, assignee: "cap"),
            task("Waiting task", status: .blocked, assignee: "storm"),
            task("Finished work", status: .done, assignee: "loki"),
        ]
        let events = [event(8, taskID: "Finished work", type: "completed", createdAt: "2026-12-10T11:48:00Z")]
        let summary = NativeBoardShareSummary.make(
            environmentName: "Surface",
            connection: .cached,
            eventStreamState: .off,
            requests: tasks,
            events: events,
            eventsAvailable: true,
            now: now,
            timeZone: timeZone)

        XCTAssertTrue(summary.contains("Surface · SAVED COPY"))
        XCTAssertTrue(summary.contains("1 task needs attention."))
        XCTAssertTrue(summary.contains("Cap is working on “Current work”."))
        XCTAssertTrue(summary.contains("Finished tasks on this board: 1."))
        XCTAssertTrue(summary.contains("Finished “Finished work” 12 minutes ago."))
        XCTAssertFalse(summary.localizedCaseInsensitiveContains("token"))
        XCTAssertFalse(summary.localizedCaseInsensitiveContains("bridgeurl"))
    }

    func testHumanNotificationCopyKeepsFailureTypesDistinct() {
        XCTAssertEqual(NativeHumanCopy.eventLabel("completed"), "Finished")
        XCTAssertEqual(NativeHumanCopy.eventLabel("gave_up"), "Work stopped")
        XCTAssertEqual(NativeHumanCopy.eventLabel("worker_lost"), "Work stopped unexpectedly")
        XCTAssertEqual(NativeHumanCopy.eventLabel("protocol_violation"), "Unexpected response")

        let approval = HermesNotification(
            id: "3",
            eventId: 3,
            taskId: "task",
            taskTitle: "Review this",
            notificationClass: .approvalRequired,
            message: "review-required: Please check the change.",
            createdAt: "",
            eventType: "blocked")
        XCTAssertEqual(approval.displayLabel, "Needs your review")
        XCTAssertEqual(
            NativeHumanCopy.notificationMessage(approval),
            "This task needs your review: Please check the change.")
        let missingType = HermesNotification(
            id: "4",
            eventId: 4,
            taskId: "task",
            taskTitle: "Other task",
            notificationClass: .failed,
            message: "",
            createdAt: "",
            eventType: nil)
        XCTAssertEqual(NativeHumanCopy.notificationMessage(missingType), "Update on this task.")
        XCTAssertEqual(NativeHumanCopy.assigneeDisplayName("cap"), "Cap")
        XCTAssertEqual(NativeHumanCopy.assigneeDisplayName("strategist"), "Xavier")
        XCTAssertEqual(
            NativeHumanCopy.connectionSummary(
                .live,
                environmentName: "Surface",
                eventStreamState: .live),
            "You're viewing Surface. Live updates are connected.")
        XCTAssertEqual(
            NativeHumanCopy.feedExplanation(.cached),
            "We couldn't load the latest copy. Showing what was saved.")
    }

    private func parse(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    private func task(
        _ id: String,
        status: HermesRequestStatus,
        assignee: String,
        createdAt: String = ""
    ) -> HermesRequest {
        HermesRequest(
            id: id,
            title: id,
            body: "",
            status: status,
            assignee: assignee,
            tenant: "default",
            createdAt: createdAt)
    }

    private func event(
        _ id: Int,
        taskID: String,
        type: String,
        createdAt: String = ""
    ) -> HermesBoardEvent {
        HermesBoardEvent(
            eventId: id,
            taskId: taskID,
            taskTitle: taskID,
            taskStatus: "",
            type: type,
            actor: "",
            message: "",
            createdAt: createdAt,
            payloadText: "")
    }
}
