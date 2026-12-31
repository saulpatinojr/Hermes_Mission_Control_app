import XCTest
@testable import MissionControl

final class ConnectionPageTests: XCTestCase {
    private let zone = TimeZone(identifier: "America/Chicago")!
    private let now = ISO8601DateFormatter().date(from: "2026-12-31T15:41:00Z")!

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func facts(
        _ watch: ConnectionWatch,
        connection: ConnectionState,
        liveUpdates: EventStreamState = .live
    ) -> ConnectionPageModel.Facts {
        .init(
            device: "This phone",
            connection: connection,
            liveUpdates: liveUpdates,
            watch: watch,
            boardFrom: watch.lastGood,
            lastChange: date("2026-12-31T15:39:00Z"),
            notifications: ("Off", "Turn them on in Settings", false))
    }

    func testAnInterruptionRunsFromTheLastGoodCheckToTheNextOne() throws {
        var watch = ConnectionWatch()
        watch.record(nil, at: date("2026-12-31T02:00:00Z"))
        watch.record(nil, at: date("2026-12-31T02:04:00Z"))
        watch.record(.computer, at: date("2026-12-31T03:00:00Z"))
        watch.record(.computer, at: date("2026-12-31T04:00:00Z"))
        XCTAssertEqual(watch.current?.words(now: now, timeZone: zone), "Missed since Wed 8:04 PM")
        XCTAssertNil(watch.goodSince)

        watch.record(nil, at: date("2026-12-31T13:10:00Z"))
        XCTAssertNil(watch.current)
        XCTAssertEqual(watch.interruptions.count, 1)
        XCTAssertEqual(
            watch.interruptions[0].words(now: now, timeZone: zone),
            "Missed from Wed 8:04 PM, back by 7:10 AM")
        XCTAssertEqual(watch.goodSince, date("2026-12-31T13:10:00Z"))

        let copy = try JSONDecoder().decode(ConnectionWatch.self, from: JSONEncoder().encode(watch))
        XCTAssertEqual(copy, watch)
    }

    func testTheReasonBehindAnOfflineDeviceShowsOnceItIsOnline() {
        var watch = ConnectionWatch()
        watch.record(.device, at: now)
        watch.record(.board, at: now.addingTimeInterval(60))
        watch.record(.computer, at: now.addingTimeInterval(120))
        XCTAssertEqual(watch.interruptions.map(\.trouble), [.board])
        for step in 0..<60 {
            let start = now.addingTimeInterval(Double(1000 + step * 100))
            watch.record(nil, at: start)
            watch.record(.computer, at: start.addingTimeInterval(50))
        }
        XCTAssertEqual(watch.interruptions.count, ConnectionWatch.mostInterruptions)
    }

    func testErrorsSayWhereTheWayStopped() {
        XCTAssertEqual(ConnectionTrouble.of(URLError(.notConnectedToInternet), computerAnswered: false), .device)
        XCTAssertEqual(ConnectionTrouble.of(URLError(.timedOut), computerAnswered: false), .computer)
        XCTAssertEqual(ConnectionTrouble.of(URLError(.timedOut), computerAnswered: true), .board)
        XCTAssertEqual(
            ConnectionTrouble.of(BridgeError.http(status: 401, detail: nil), computerAnswered: true), .refused)
        XCTAssertEqual(
            ConnectionTrouble.of(BridgeError.http(status: 502, detail: nil), computerAnswered: false), .board)
        XCTAssertNil(ConnectionTrouble.of(URLError(.cancelled), computerAnswered: false))
        XCTAssertNil(ConnectionTrouble.of(CancellationError(), computerAnswered: false))
    }

    func testARunningConnectionSaysSinceWhen() {
        var watch = ConnectionWatch()
        watch.record(nil, at: date("2026-12-31T13:10:00Z"))
        watch.record(nil, at: now)
        let model = ConnectionPageModel.derive(facts(watch, connection: .live), now: now, timeZone: zone)
        XCTAssertTrue(model.isGood)
        XCTAssertEqual(model.title, "Everything is running")
        XCTAssertEqual(model.words, "No trouble seen since 7:10 AM. Checked just now.")
        XCTAssertEqual(
            model.rows.map(\.tag),
            ["Online", "Answering", "Up to date", "On", "Off", "Can’t tell"])
        XCTAssertEqual(model.rows[1].words, "Since 7:10 AM")
        XCTAssertEqual(model.rows[2].words, "Last change 2 minutes ago")
    }

    func testALostComputerClaimsNothingItCannotSee() {
        var watch = ConnectionWatch()
        watch.record(nil, at: date("2026-12-30T21:00:00Z"))
        watch.record(.computer, at: now)
        let lost = ConnectionPageModel.derive(
            facts(watch, connection: .cached, liveUpdates: .off), now: now, timeZone: zone)
        XCTAssertFalse(lost.isGood)
        XCTAssertEqual(lost.title, "Can’t reach your computer")
        XCTAssertEqual(
            lost.rows.map(\.tag),
            ["Has internet", "Not answering", "Saved copy", "Off", "Off", "Can’t tell"])
        XCTAssertEqual(lost.rows[1].words, "Last answered Wed 3:00 PM")
        XCTAssertEqual(lost.rows[2].words, "Showing the one from yesterday, 3:00 PM")

        let unknown = ConnectionPageModel.derive(
            facts(ConnectionWatch(), connection: .offline, liveUpdates: .off), now: now, timeZone: zone)
        XCTAssertEqual(unknown.title, "Not checked yet")
        XCTAssertEqual(unknown.rows.prefix(2).map(\.tag), ["Can’t tell", "Can’t tell"])
    }

    @MainActor
    func testTheShelfHoldsOneThingForEachAgent() {
        func line(_ id: String, _ agent: String) -> BoardLine {
            BoardLine(
                task: HermesRequest(
                    id: id, title: id, body: "", status: .done, assignee: agent, tenant: "default",
                    createdAt: "2026-12-31T15:00:00Z"),
                tag: "Finished", words: "", date: nil)
        }
        XCTAssertEqual(
            QuietOffice.shelf([line("1", "thor"), line("2", "thor"), line("3", ""), line("4", "hulk")]),
            ["thor", "hulk"])
    }
}
