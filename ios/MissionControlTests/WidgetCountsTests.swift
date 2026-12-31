import XCTest
@testable import MissionControl

final class WidgetCountsTests: XCTestCase {
    private let zone = TimeZone(identifier: "America/Chicago")!
    private let now = ISO8601DateFormatter().date(from: "2026-12-31T15:41:00Z")!

    private func counts(_ date: String, working: Int = 3) -> WidgetCounts {
        WidgetCounts(
            working: working, stuck: 1, forYou: 1, ready: 2,
            date: ISO8601DateFormatter().date(from: date)!)
    }

    func testTheWidgetAlwaysSaysFromWhenItIs() {
        XCTAssertEqual(counts("2026-12-31T15:40:00Z").asOf(now: now, timeZone: zone), "As of 9:40 AM")
        XCTAssertEqual(counts("2026-12-30T21:00:00Z").asOf(now: now, timeZone: zone), "As of yesterday, 3:00 PM")
        XCTAssertEqual(counts("2026-12-28T21:00:00Z").asOf(now: now, timeZone: zone), "As of Dec 28")
        XCTAssertEqual(WidgetCounts.changes(after: now, timeZone: zone).map { $0.timeIntervalSince(now) > 0 }, [true, true])
    }

    func testOnlyWhatChangedDrawsTheWidgetAgain() throws {
        let suite = "WidgetCountsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WidgetCountsStore(defaults: defaults)
        XCTAssertFalse(store.save(nil))
        XCTAssertTrue(store.save(counts("2026-12-31T15:00:00Z")))
        XCTAssertFalse(store.save(counts("2026-12-31T15:01:00Z")))
        XCTAssertTrue(store.save(counts("2026-12-31T15:02:00Z", working: 2)))
        XCTAssertTrue(store.save(counts("2026-12-31T15:30:00Z", working: 2)))
        XCTAssertEqual(store.load(), counts("2026-12-31T15:30:00Z", working: 2))
        XCTAssertTrue(store.save(nil))
        XCTAssertNil(store.load())
    }
}
