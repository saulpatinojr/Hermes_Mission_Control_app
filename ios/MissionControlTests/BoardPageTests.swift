import SwiftUI
import XCTest
@testable import MissionControl

final class BoardPageTests: XCTestCase {
    private let zone = TimeZone(identifier: "America/Chicago")!
    /// Thursday, December 31, 2026, 9:41 AM in Chicago.
    private let now = ISO8601DateFormatter().date(from: "2026-12-31T15:41:00Z")!

    private func task(
        _ id: String,
        _ status: HermesRequestStatus,
        _ assignee: String = "fury",
        added: String = "2026-12-31T12:16:00Z"
    ) -> HermesRequest {
        HermesRequest(
            id: id, title: "Task \(id)", body: "", status: status,
            assignee: assignee, tenant: "default", createdAt: added)
    }

    private func event(
        _ number: Int, _ taskID: String, _ type: String,
        message: String = "", payload: String = "", at date: String = "2026-12-31T13:54:00Z"
    ) -> HermesBoardEvent {
        HermesBoardEvent(
            eventId: number, taskId: taskID, taskTitle: "Task \(taskID)", taskStatus: "",
            type: type, actor: "fury", message: message, createdAt: date, payloadText: payload)
    }

    private func pressure(_ tasks: [[String: Any]]) throws -> NativePressureSnapshot {
        try NativePressureSnapshot.map(["ok": true, "tasks": tasks])
    }

    private func detail(_ request: HermesRequest, runs: Int = 1, reason: String? = nil) -> HermesTaskDetail {
        HermesTaskDetail(
            request: request, parents: [], children: [], result: nil, failureInfo: nil,
            blockReason: reason, taskFields: [], commentCount: 0, runCount: runs)
    }

    // MARK: What the agent wrote

    func testAgentWordsAreReadFromTheRecordAndNeverShownAsCode() {
        XCTAssertEqual(
            AgentWords.words(
                message: #"{"reason":"review-required: Is one page enough?"}"#,
                payloadText: #"{"reason":"review-required: Is one page enough?"}"#),
            "Is one page enough?")
        XCTAssertEqual(AgentWords.words(message: "The folder is missing.", payloadText: ""), "The folder is missing.")
        XCTAssertNil(AgentWords.words(message: #"{"kind":"capability"}"#, payloadText: #"{"kind":"capability"}"#))
        XCTAssertNil(AgentWords.words(message: "Task activity recorded.", payloadText: ""))
        XCTAssertNil(AgentWords.clean("needs_input"))
        XCTAssertNil(AgentWords.clean("  "))
    }

    func testTheNewestBlockDecidesWhetherATaskIsStuckOrWaitsForReview() throws {
        let request = task("a", .blocked)
        let moments = [
            event(5, "a", "blocked", payload: #"{"reason":"review-required: Look at draft 1"}"#),
            event(9, "a", "blocked", payload: #"{"reason":"The export folder can’t be reached."}"#),
            event(7, "b", "blocked", payload: #"{"reason":"review-required: Someone else’s"}"#),
        ].map(BoardMoment.init)
        let waiting = try XCTUnwrap(WaitingTask.derive(task: request, moments: moments))
        XCTAssertEqual(waiting.kind, .stuck)
        XCTAssertEqual(waiting.line, "The export folder can’t be reached.")
        XCTAssertEqual(waiting.tag(now: now, timeZone: zone), "Stuck since 7:54 AM")

        let review = try XCTUnwrap(WaitingTask.derive(task: request, moments: [moments[0]]))
        XCTAssertEqual(review.kind, .review)
        XCTAssertEqual(review.line, "Fury says: “Look at draft 1”")
        XCTAssertEqual(review.tag(now: now, timeZone: zone), "Waiting for your review")
    }

    func testAWaitingTaskWithoutWordsSaysSoAndOthersDoNotWait() throws {
        let stuck = try XCTUnwrap(WaitingTask.derive(task: task("a", .blocked, "ironman"), moments: []))
        XCTAssertEqual(stuck.line, "Iron Man didn’t say why.")
        XCTAssertEqual(stuck.tag(), "Stuck")
        let fromDetail = try XCTUnwrap(WaitingTask.derive(
            task: task("a", .blocked), moments: [],
            detail: detail(task("a", .blocked), reason: "review-required: Ready?")))
        XCTAssertEqual(fromDetail.kind, .review)
        XCTAssertEqual(fromDetail.line, "Fury asks: “Ready?”")
        XCTAssertEqual(WaitingTask.derive(task: task("a", .review), moments: [])?.kind, .review)
        XCTAssertNil(WaitingTask.derive(task: task("a", .running), moments: []))
        XCTAssertNil(WaitingTask.derive(task: task("a", .done), moments: []))
    }

    // MARK: The board

    func testTheBoardSortsTasksIntoWhatAPersonNeeds() throws {
        let requests = [
            task("done-old", .done, "thor"),
            task("next", .todo, "thor", added: "2026-12-31T11:41:00Z"),
            task("ready", .ready, "dazzler"),
            task("run", .running, "thor"),
            task("stuck", .blocked, "ironman"),
            task("look", .review),
            task("done-now", .done, "spidey"),
            task("away", .archived),
            task("look", .review),
        ]
        let times = try pressure([
            ["task_id": "run", "status": "running", "reconstruction_matches": true,
             "active_run": ["started_at": now.timeIntervalSince1970 - 42 * 60]],
            ["task_id": "done-now", "status": "done", "reconstruction_matches": true,
             "current_state_since": now.timeIntervalSince1970 - 20 * 60,
             "time_in_state_seconds": ["running": 18 * 60, "ready": 60]],
            ["task_id": "done-old", "status": "done", "reconstruction_matches": true,
             "current_state_since": now.timeIntervalSince1970 - 30 * 3_600],
        ])
        let model = BoardPageModel.derive(
            requests: requests, events: [], pressure: times, now: now, timeZone: zone)

        XCTAssertEqual(model.needsYou.map(\.id), ["look", "stuck"])
        XCTAssertEqual(model.working.map(\.words), ["Thor, 42 minutes so far"])
        XCTAssertEqual(model.nextUp.map(\.words), ["Dazzler, ready to start", "Thor, added 4 hours ago"])
        XCTAssertEqual(model.finishedToday.map(\.words), ["Spidey, 9:21 AM, took 18 minutes"])
        XCTAssertEqual(model.finishedEarlier.map(\.words), ["Thor, yesterday, 3:41 AM"])
        XCTAssertEqual(model.putAway.map(\.id), ["away"])
        XCTAssertFalse(model.isEmpty)
        XCTAssertEqual(model.words(for: requests[3]), "Thor, 42 minutes so far")
    }

    func testTheBoardStaysHonestWithoutTimes() {
        let model = BoardPageModel.derive(
            requests: [task("run", .running, "thor"), task("done", .done, "unassigned")],
            events: [], now: now, timeZone: zone)
        XCTAssertEqual(model.working.map(\.words), ["Thor, working now"])
        XCTAssertTrue(model.finishedToday.isEmpty)
        XCTAssertEqual(model.finishedEarlier.map(\.words), ["No agent yet"])
        XCTAssertTrue(BoardPageModel.derive(requests: [], events: []).isEmpty)
    }

    func testATimeThatDoesNotLeadToTheShownStateIsNotUsed() throws {
        let times = try pressure([
            ["task_id": "done", "status": "done", "reconstruction_matches": false,
             "current_state_since": now.timeIntervalSince1970 - 60],
        ])
        let model = BoardPageModel.derive(
            requests: [task("done", .done)],
            events: [event(4, "done", "completed", at: "2026-12-31T14:00:00Z")],
            pressure: times, now: now, timeZone: zone)
        XCTAssertEqual(model.finishedToday.map(\.words), ["Fury, 8:00 AM"])
    }

    // MARK: Time and history of one task

    func testTimeComesFromTheBoardAndThenFromTheWorkSessions() throws {
        let request = task("a", .blocked)
        let waiting = WaitingTask.derive(
            task: request, moments: [event(1, "a", "blocked", message: "review-required: ok?")].map(BoardMoment.init))
        let times = try pressure([
            ["task_id": "a", "status": "blocked",
             "time_in_state_seconds": ["ready": 1_680, "running": 4_200, "blocked": 6_420]],
        ])
        let fromBoard = try XCTUnwrap(TaskTimeModel.derive(
            task: request, waiting: waiting, time: times.tasks?.first, runs: [], now: now))
        XCTAssertEqual(fromBoard.segments.map(\.part), [.waitingToStart, .working, .waitingForYou])
        XCTAssertEqual(
            fromBoard.segments.map { NativeDurationFormatter.short($0.seconds) },
            ["28 min", "1 h 10 min", "1 h 47 min"])

        let run = HermesRun(
            id: "r", requestId: "a", status: .running, profile: "fury",
            startedAt: "2026-12-31T12:46:00Z", finishedAt: nil, summary: nil, error: nil)
        let fromRuns = try XCTUnwrap(TaskTimeModel.derive(
            task: request, waiting: nil, time: nil, runs: [run], now: now))
        XCTAssertEqual(fromRuns.segments.map(\.part), [.waitingToStart, .working])
        XCTAssertEqual(fromRuns.total, 3 * 3_600 + 25 * 60)
        XCTAssertNil(TaskTimeModel.derive(task: request, waiting: nil, time: nil, runs: []))
    }

    func testWhatHappenedLeavesOutSignsOfLifeAndNamesTheRest() {
        func change(_ number: Int, _ type: String, _ message: String = "") -> HermesTaskEvent {
            HermesTaskEvent(
                id: "\(number)", eventId: number, taskId: "a", type: type, actor: "fury",
                message: message, createdAt: "2026-12-31T13:54:00Z", payloadText: "")
        }
        let list = TaskHappening.list([
            change(6, "blocked", "review-required: Is it enough?"),
            change(5, "heartbeat"),
            change(4, "commented"),
            change(3, "spawned"),
            change(2, "claimed"),
            change(1, "created"),
        ])
        XCTAssertEqual(list.map(\.title), ["Asked for your review", "Started working", "Added to the board"])
        XCTAssertEqual(list.first?.words, "Is it enough?")
    }

    // MARK: Answers

    func testAnswersBecomeTheRightWritesForTheStateOfTheTask() {
        XCTAssertEqual(
            TaskAnswer.approve(note: " ").steps(for: .blocked), [.comment("Approved."), .unblock])
        XCTAssertEqual(
            TaskAnswer.approve(note: "Good work").steps(for: .review), [.approveReview("Approved. Good work")])
        XCTAssertEqual(
            TaskAnswer.sendBack(reason: "Add prices").steps(for: .blocked),
            [.comment("Not approved yet. Please change this first: Add prices"), .unblock])
        XCTAssertEqual(TaskAnswer.sendBack(reason: "Add prices").steps(for: .review), [.sendBackReview("Add prices")])
        XCTAssertEqual(TaskAnswer.reply("Use folder B").steps(for: .blocked), [.comment("Use folder B"), .unblock])
        XCTAssertEqual(
            TaskAnswer.giveTo(agent: "thor", note: "").steps(for: .blocked), [.assign("thor"), .unblock])
        XCTAssertEqual(
            TaskAnswer.giveTo(agent: "thor", note: "Yours").steps(for: .ready), [.comment("Yours"), .assign("thor")])
    }

    func testAnswersThatDoNotFitAreNotSent() {
        XCTAssertNil(TaskAnswer.sendBack(reason: "  ").steps(for: .blocked))
        XCTAssertNil(TaskAnswer.reply("").steps(for: .blocked))
        XCTAssertNil(TaskAnswer.reply("Hello").steps(for: .review))
        XCTAssertNil(TaskAnswer.approve(note: "").steps(for: .running))
        XCTAssertNil(TaskAnswer.approve(note: "").steps(for: .done))
        XCTAssertNil(TaskAnswer.giveTo(agent: "thor", note: "").steps(for: .running))
        XCTAssertNil(TaskAnswer.giveTo(agent: " ", note: "").steps(for: .blocked))
        XCTAssertEqual(
            TaskAnswer.giveTo(agent: "thor", note: "").actions(for: .blocked), [.reassign, .approveAndResume])
    }

    func testAnAnswerStopsWhenTheTaskIsNoLongerTheOneTheySaw() {
        let request = task("a", .blocked)
        let seen = TaskSeen(task: request, detail: detail(request, runs: 2))
        XCTAssertNil(seen.change(since: detail(request, runs: 2)))
        XCTAssertNotNil(seen.change(since: detail(request, runs: 3)))
        XCTAssertNotNil(seen.change(since: detail(task("a", .running), runs: 2)))
        XCTAssertEqual(
            seen.change(since: detail(task("a", .blocked, "thor"), runs: 2)),
            "The task went to someone else while you were reading. It is now with Thor, so nothing was sent.")
    }

    // MARK: Words for times

    func testMomentsAndShortDurations() {
        func moment(_ value: String) -> String {
            HumanTimeFormatter.moment(
                HumanTimeFormatter.date(from: value)!, relativeTo: now, timeZone: zone)
        }
        XCTAssertEqual(moment("2026-12-31T14:40:00Z"), "8:40 AM")
        XCTAssertEqual(moment("2026-12-30T21:00:00Z"), "yesterday, 3:00 PM")
        XCTAssertEqual(moment("2026-12-28T21:00:00Z"), "Dec 28")
        XCTAssertEqual(moment("2025-12-28T21:00:00Z"), "Dec 28, 2025")
        XCTAssertEqual(NativeDurationFormatter.short(20), "under 1 min")
        XCTAssertEqual(NativeDurationFormatter.short(7_200), "2 h")
        XCTAssertEqual(NativeDurationFormatter.short(90_000), "1 day")
        XCTAssertEqual(NativeDurationFormatter.label(3_660), "1 hour and 1 minute")
    }

    // MARK: Agents and history

    func testEveryAgentOnTheRosterSaysWhatItIsFor() throws {
        for profile in AgentRoster.profiles {
            let story = try XCTUnwrap(AgentStory.story(callsign: profile.callsign), profile.callsign)
            XCTAssertTrue(story.purpose.hasSuffix("."), profile.callsign)
            XCTAssertEqual(Set(story.goodAt).count, 4, profile.callsign)
        }
        XCTAssertNil(AgentStory.story(callsign: nil))
    }

    func testAnAgentsRecordUsesOnlyWhatTheBoardReports() throws {
        let requests = [task("a", .done), task("b", .done), task("c", .running)]
        var card = try XCTUnwrap(AgentRoster.makeCards(agents: [], requests: requests, isDemo: false)
            .first { $0.callsign == "fury" })
        XCTAssertEqual(
            AgentRecord.derive(card: card, tasks: requests, pressure: nil),
            AgentRecord(finished: nil, failed: nil, minutesPerTask: nil))
        card.doneCount = 31
        card.failedCount = 2
        let times = try pressure([
            ["task_id": "a", "status": "done", "time_in_state_seconds": ["running": 2_100]],
            ["task_id": "b", "status": "done", "time_in_state_seconds": ["running": 3_660]],
            ["task_id": "c", "status": "running", "time_in_state_seconds": ["running": 90_000]],
        ])
        XCTAssertEqual(
            AgentRecord.derive(card: card, tasks: requests, pressure: times),
            AgentRecord(finished: 31, failed: 2, minutesPerTask: 48))
        let work = BoardPageModel.derive(requests: requests + [task("d", .review, "thor")], events: [])
            .tasks(of: "fury")
        XCTAssertEqual(work.open.map(\.id), ["c"])
        XCTAssertEqual(work.finished.map(\.id), ["a", "b"])
        XCTAssertTrue(work.waiting.isEmpty)
    }

    func testHistoryShowsOneDayAndCountsIt() throws {
        let days = HistoryDay.lastDays(5, now: now, timeZone: zone)
        XCTAssertEqual(days.map(\.name), ["Today", "Wed", "Tue", "Mon", "Sun"])
        XCTAssertEqual(days.map(\.number), [nil, "30", "29", "28", "27"])
        XCTAssertEqual(days.map(\.title).prefix(2), ["Today, Thursday", "Wednesday, Dec 30"])

        let events = [
            event(9, "a", "completed", at: "2026-12-31T15:21:00Z"),
            event(8, "a", "heartbeat", at: "2026-12-31T15:20:00Z"),
            event(7, "b", "blocked", payload: #"{"reason":"No access"}"#, at: "2026-12-31T14:40:00Z"),
            event(6, "c", "blocked", message: "review-required: Enough?", at: "2026-12-31T13:54:00Z"),
            event(5, "d", "gave_up", at: "2026-12-31T05:59:00Z"),
        ]
        let times = try pressure([
            ["task_id": "a", "status": "done", "time_in_state_seconds": ["running": 1_080]],
        ])
        let today = HistoryPageModel.derive(
            day: days[0], requests: [task("a", .done, "spidey")], events: events,
            hasOlderEvents: true, pressure: times, timeZone: zone)
        XCTAssertEqual(today.entries.map(\.kind), [.finished, .stuck, .review])
        XCTAssertEqual(today.entries.map(\.words), ["Took 18 minutes", "No access", "Enough?"])
        XCTAssertEqual(today.entries.first?.assignee, "spidey")
        XCTAssertEqual(today.count(.finished), 1)
        XCTAssertEqual(today.count(.failed), 0)
        XCTAssertTrue(today.isWholeDay)

        // 11:59 PM the evening before belongs to the day before.
        let yesterday = HistoryPageModel.derive(
            day: days[1], requests: [], events: events, hasOlderEvents: true, timeZone: zone)
        XCTAssertEqual(yesterday.entries.map(\.kind), [.failed])
        XCTAssertFalse(yesterday.isWholeDay)
    }

    func testARefreshKeepsTheOlderDaysThatWereLoaded() {
        let older = [event(5, "a", "completed"), event(4, "a", "claimed"), event(2, "a", "created")]
        let page = HermesBoardEventPage(
            events: [event(6, "b", "completed"), event(5, "a", "completed")], nextBefore: "5")
        let joined = page.joined(to: older, olderNextBefore: "2")
        XCTAssertEqual(joined.events.map(\.eventId), [6, 5, 4, 2])
        XCTAssertEqual(joined.nextBefore, "2")
        // A gap in between would hide changes, so the older ones go.
        let far = HermesBoardEventPage(events: [event(90, "b", "completed")], nextBefore: "90")
        XCTAssertEqual(far.joined(to: older, olderNextBefore: "2"), far)
        XCTAssertEqual(page.joined(to: [], olderNextBefore: nil), page)
    }

    func testHandingOverNeedsATitleAndKeepsItsKey() {
        var draft = HandOver(key: "k")
        XCTAssertEqual(draft.agentName, "Cap")
        draft.title = "  "
        XCTAssertFalse(draft.canSend)
        draft.title = " Compare the two backup services "
        XCTAssertTrue(draft.canSend)
        XCTAssertEqual(draft.cleanTitle, "Compare the two backup services")
        XCTAssertEqual(draft.key, "k")
        XCTAssertFalse(HandOver.isStarted(nil))
        XCTAssertFalse(HandOver.isStarted(task("a", .ready)))
        XCTAssertTrue(HandOver.isStarted(task("a", .running)))
    }

    // MARK: Documents and search

    private func output(
        _ id: String, _ title: String, type: String = "text/markdown",
        by agent: String = "beast", at date: String = "2026-12-31T15:29:00Z", available: Bool = true
    ) -> HermesOutput {
        HermesOutput(
            id: id, taskId: "a", runId: nil, title: title, producingAgent: agent, status: .draft,
            kind: .file, contentType: type, size: 10, createdAt: date, available: available)
    }

    func testDocumentsSayWhatTheyAreAndStandUnderTheirDay() {
        let rows = [
            output("1", "network-diagram.png", type: "image/png", at: "2026-12-30T15:00:00Z"),
            output("2", "backup-article.md"),
            output("3", "old.txt", type: "text/plain; charset=utf-8", at: "2026-12-28T15:00:00Z", available: false),
        ].map { DocumentRow(output: $0, task: task("a", .running), terms: nil) }
        XCTAssertEqual(rows.map(\.title), ["Network Diagram", "Backup Article", "Old"])
        XCTAssertEqual(rows.map { $0.words(now: now, timeZone: zone) }, [
            "Picture, opens on your computer only", "Text, 12 minutes ago", "Text, no longer on your computer",
        ])
        let days = DocumentDay.group(rows, now: now, timeZone: zone)
        XCTAssertEqual(days.map(\.title), ["Today", "Yesterday", "Monday, Dec 28"])
        XCTAssertTrue(rows[1].matches("backup beast"))
        XCTAssertFalse(rows[1].matches("backup thor"))
    }

    func testADocumentIsCutIntoTheParagraphsAPageNeeds() {
        let source = """
        ---
        title: hidden
        ---
        # Cost summary

        Storage grew
        by 12%.

        ## Three savings
        1. Keep backups for 90 days
           instead of a year.
        - Turn off servers
          - at night
        - [x] Checked
        > Said by Fury
        ***
        | a | b |
        | - | - |

        ```swift
        let a = 1

        ```
        #nottitle
        """
        XCTAssertEqual(DocumentBlock.parse(source), [
            .heading(level: 1, text: "Cost summary"),
            .paragraph("Storage grew by 12%."),
            .heading(level: 2, text: "Three savings"),
            .item(mark: "1.", text: "Keep backups for 90 days instead of a year.", depth: 0),
            .item(mark: "•", text: "Turn off servers", depth: 0),
            .item(mark: "•", text: "at night", depth: 1),
            .item(mark: "✓", text: "Checked", depth: 0),
            .quote("Said by Fury"),
            .line,
            .fixed("| a | b |\n| - | - |"),
            .fixed("let a = 1\n"),
            .paragraph("#nottitle"),
        ])
        XCTAssertEqual(DocumentBlock.parse(""), [])
        XCTAssertEqual(DocumentBlock.parse("```\nopen"), [.fixed("open")])
    }

    func testSearchLooksThroughTasksAndWhatAgentsAreGoodAt() throws {
        let requests = [task("a", .running, "beast"), task("b", .done, "thor")]
        XCTAssertEqual(PageSearch.tasks("task beast", in: requests).map(\.id), ["a"])
        XCTAssertTrue(PageSearch.tasks(" ", in: requests).isEmpty)
        let cards = AgentRoster.makeCards(agents: [], requests: requests, isDemo: false)
        let found = PageSearch.agents("backup", in: cards)
        XCTAssertEqual(found.map(\.callsign), ["panther"])
        XCTAssertEqual(
            PageSearch.agentWords(try XCTUnwrap(found.first), query: "backup"),
            "Terraform builder. Good at: backup and restore")
        XCTAssertEqual(PageSearch.agents("cost analyst", in: cards).map(\.callsign), ["fury"])
    }

    // MARK: Pages

    /// Lays out every new page once, by day, at night and with large text.
    @MainActor
    func testTheBoardTheTaskAndTheAnswerLayOut() async throws {
        let state = AppState()
        await state.refresh()
        let waiting = try XCTUnwrap(state.boardPageModel().needsYou.first)
        await state.loadTaskDetail(requestID: waiting.id)
        let pages: [AnyView] = [
            AnyView(BoardView()),
            AnyView(NavigationStack { RequestDetailView(task: waiting.task) }),
            AnyView(NavigationStack { HistoryPage() }),
            AnyView(NavigationStack { OutputsView() }),
            AnyView(DocumentSheet(output: DemoBoard.outputs[0])),
            AnyView(NavigationStack { SearchPage() }),
            AnyView(ConnectionSheet()),
            AnyView(DisconnectedStrip(trouble: .computer)),
            AnyView(SettingsView()),
            AnyView(NavigationStack { TechnicalDetailsPage() }),
            AnyView(LivingOfficeView()),
            AnyView(OfficeTaskSheet(content: .needsYou)),
            AnyView(OfficeTaskSheet(content: .counter(.linedUp))),
            AnyView(OfficeTaskSheet(content: .unassigned([waiting.task]))),
            AnyView(NavigationStack { QuietOffice(
                finished: state.boardPageModel().finishedEarlier,
                next: state.boardPageModel().nextUp,
                resting: state.officeScreenModel().office.occupants,
                onSelect: { _ in },
                onHandOver: {}) }),
            AnyView(AgentSheet(card: try XCTUnwrap(state.rosterScreenModel().cards.first))),
            AnyView(HandOverSheet(agent: "fury")),
            AnyView(TaskAnswerSheet(request: TaskAnswerRequest(kind: .giveToAnother, task: waiting.task))),
        ]
        for page in pages {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let host = UIHostingController(
                    rootView: page.environmentObject(state).environment(\.dynamicTypeSize, size))
                host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
                host.view.layoutIfNeeded()
                XCTAssertGreaterThan(host.view.bounds.height, 0)
            }
        }
    }
}
