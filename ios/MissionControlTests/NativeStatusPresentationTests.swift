import XCTest
@testable import MissionControl

final class NativeStatusPresentationTests: XCTestCase {
    func testBadgeAndBannerAgreeForEveryConnectionAndStreamState() {
        let connections: [ConnectionState] = [.live, .cached, .offline, .simulated]
        let streams: [EventStreamState] = [.off, .live, .reconnecting, .checkingRegularly]

        for connection in connections {
            for stream in streams {
                let presentation = NativeStatusPresentation.derive(
                    connection: connection,
                    eventStream: stream)

                if presentation.badgeTitle == "CONNECTED" {
                    XCTAssertEqual(connection, .live)
                    XCTAssertEqual(stream, .live)
                    XCTAssertEqual(presentation.badgeTone, .live)
                }

                if connection == .live && stream != .live {
                    XCTAssertNotEqual(presentation.badgeTone, .live)
                }

                if connection != .simulated {
                    switch stream {
                    case .off:
                        XCTAssertNil(presentation.bannerMessage)
                    case .live:
                        XCTAssertTrue(presentation.bannerMessage?.contains("Live updates") == true)
                    case .reconnecting:
                        XCTAssertNotEqual(presentation.badgeTitle, "CONNECTED")
                        XCTAssertTrue(presentation.bannerMessage?.contains("reconnecting") == true)
                    case .checkingRegularly:
                        XCTAssertNotEqual(presentation.badgeTitle, "CONNECTED")
                        XCTAssertTrue(presentation.bannerMessage?.contains("check for changes regularly") == true)
                    }
                }

                if connection == .live && stream == .reconnecting {
                    XCTAssertEqual(presentation.badgeTitle, "RECONNECTING")
                    XCTAssertEqual(presentation.badgeTone, .cached)
                    XCTAssertEqual(presentation.bannerTone, .cached)
                    XCTAssertTrue(presentation.bannerMessage?.contains("Reconnecting… Live updates are paused") == true)
                    XCTAssertFalse(presentation.bannerMessage?.contains("Reconnecting….") == true)
                }

                if connection == .live && stream == .checkingRegularly {
                    XCTAssertEqual(presentation.badgeTitle, "CHECKING FOR CHANGES")
                    XCTAssertTrue(presentation.bannerMessage?.contains("check for changes regularly") == true)
                }

                if connection == .live && stream == .off {
                    XCTAssertEqual(presentation.badgeTitle, "CHECKED")
                    XCTAssertNil(presentation.bannerMessage)
                }

                if connection == .cached {
                    XCTAssertEqual(presentation.badgeTitle, "SAVED COPY")
                    XCTAssertEqual(presentation.badgeTone, .cached)
                }
                if connection == .offline {
                    XCTAssertEqual(presentation.badgeTitle, "UNAVAILABLE")
                    XCTAssertEqual(presentation.badgeTone, .offline)
                }
                if connection == .simulated {
                    XCTAssertEqual(presentation.badgeTitle, "DEMO")
                    XCTAssertNil(presentation.bannerMessage)
                }
            }
        }
    }

    func testLiveStreamCopyAcknowledgesCachedOrOfflineBoardData() {
        let cached = NativeStatusPresentation.derive(
            connection: .cached,
            eventStream: .live)
        let offline = NativeStatusPresentation.derive(
            connection: .offline,
            eventStream: .live)

        XCTAssertEqual(cached.badgeTitle, "SAVED COPY")
        XCTAssertTrue(cached.bannerMessage?.contains("some board details may still be out of date") == true)
        XCTAssertEqual(offline.badgeTitle, "UNAVAILABLE")
        XCTAssertTrue(offline.bannerMessage?.contains("no saved board is available yet") == true)
    }

    func testReconnectingSummaryDoesNotClaimTheBoardIsFullyUpToDate() {
        let summary = NativeHumanCopy.connectionSummary(
            .live,
            environmentName: "Example",
            eventStreamState: .reconnecting)

        XCTAssertTrue(summary.contains("Live updates are paused"))
        XCTAssertFalse(summary.contains("Everything's up to date"))
    }

    func testSharedBoardSummaryUsesTheCombinedStatusBadge() {
        let summary = NativeBoardShareSummary.make(
            environmentName: "Example",
            connection: .live,
            eventStreamState: .reconnecting,
            requests: [],
            events: [],
            eventsAvailable: false)

        XCTAssertTrue(summary.contains("Example · RECONNECTING"))
        XCTAssertFalse(summary.contains("Example · LIVE"))
    }

    func testFeedFreshnessDoesNotUseTheStreamLiveBadge() {
        XCTAssertEqual(NativeHumanCopy.feedStatusLabel(.live), "UP TO DATE")
        XCTAssertEqual(NativeHumanCopy.feedStatusLabel(.cached), "SAVED COPY")
        XCTAssertEqual(NativeHumanCopy.feedStatusLabel(.offline), "UNAVAILABLE")
        XCTAssertEqual(NativeHumanCopy.feedStatusLabel(.demo), "DEMO")
        XCTAssertEqual(NativeHumanCopy.feedStatusLabel(.capabilityOff), "NOT TURNED ON")
    }
}
