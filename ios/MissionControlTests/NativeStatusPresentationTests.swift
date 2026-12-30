import XCTest
@testable import MissionControl

final class NativeStatusPresentationTests: XCTestCase {
    func testBadgeAndBannerAgreeForEveryConnectionAndStreamState() {
        let connections: [ConnectionState] = [.live, .cached, .offline, .simulated]
        let streams: [EventStreamState] = [.off, .connecting, .live, .reconnecting, .checkingRegularly]

        for connection in connections {
            for stream in streams {
                let presentation = NativeStatusPresentation.derive(
                    connection: connection,
                    eventStream: stream)
                XCTAssertEqual(
                    presentation.badgeTitle,
                    expectedBadge(for: connection, stream: stream))
                XCTAssertEqual(
                    presentation.bannerMessage,
                    expectedBanner(for: connection, stream: stream))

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
                        break
                    case .connecting, .reconnecting:
                        XCTAssertNotEqual(presentation.badgeTitle, "CONNECTED")
                    case .checkingRegularly:
                        XCTAssertNotEqual(presentation.badgeTitle, "CONNECTED")
                    }
                }

                if connection == .live && stream == .reconnecting {
                    XCTAssertEqual(presentation.badgeTitle, "RECONNECTING")
                    XCTAssertEqual(presentation.badgeTone, .cached)
                    XCTAssertEqual(presentation.bannerTone, .cached)
                    XCTAssertTrue(presentation.bannerMessage?.contains("Reconnecting… Live updates are paused") == true)
                    XCTAssertFalse(presentation.bannerMessage?.contains("Reconnecting….") == true)
                }

                if connection != .simulated && stream == .connecting {
                    XCTAssertEqual(presentation.badgeTitle, "CONNECTING")
                    XCTAssertEqual(presentation.badgeTone, .neutral)
                    XCTAssertFalse(presentation.bannerMessage?.contains("Reconnecting") == true)
                }

                if connection == .live && stream == .checkingRegularly {
                    XCTAssertEqual(presentation.badgeTitle, "CHECKING FOR CHANGES")
                    XCTAssertTrue(presentation.bannerMessage?.contains("check for changes regularly") == true)
                }

                if connection == .live && stream == .off {
                    XCTAssertEqual(presentation.badgeTitle, "CHECKED")
                    XCTAssertNil(presentation.bannerMessage)
                }

                if connection == .cached && stream != .connecting {
                    XCTAssertEqual(presentation.badgeTitle, "SAVED COPY")
                    XCTAssertEqual(presentation.badgeTone, .cached)
                }
                if connection == .offline && stream != .connecting {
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

    func testSummarySaysWhatTheAppIsDoingWhileItWaits() {
        for connection in [ConnectionState.live, .cached, .offline] {
            XCTAssertEqual(
                NativeHumanCopy.connectionSummary(
                    connection, environmentName: "Example", eventStreamState: .connecting),
                "You're viewing Example. Connecting to your agents.")
        }
        XCTAssertEqual(
            NativeHumanCopy.connectionSummary(
                .cached, environmentName: "Example", eventStreamState: .reconnecting),
            "Couldn't reach your agents. Showing the latest saved copy. We'll keep trying.")
        XCTAssertEqual(
            NativeHumanCopy.connectionSummary(
                .cached, environmentName: "Example", eventStreamState: .off),
            "Couldn't reach your agents. Showing the latest saved copy.")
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

    private func expectedBadge(
        for connection: ConnectionState,
        stream: EventStreamState
    ) -> String {
        if stream == .connecting, connection != .simulated { return "CONNECTING" }
        switch connection {
        case .live:
            switch stream {
            case .off, .connecting: return "CHECKED"
            case .live: return "CONNECTED"
            case .reconnecting: return "RECONNECTING"
            case .checkingRegularly: return "CHECKING FOR CHANGES"
            }
        case .cached: return "SAVED COPY"
        case .offline: return "UNAVAILABLE"
        case .simulated: return "DEMO"
        }
    }

    private func expectedBanner(
        for connection: ConnectionState,
        stream: EventStreamState
    ) -> String? {
        guard connection != .simulated else { return nil }
        switch stream {
        case .off:
            return nil
        case .connecting:
            return "Connecting… Getting the latest from your agents."
        case .live:
            switch connection {
            case .live:
                return "Live updates connected. New changes will appear as they arrive."
            case .cached:
                return "Live updates connected. Live updates are connected, but some board details may still be out of date."
            case .offline:
                return "Live updates connected. Live updates are connected, but no saved board is available yet."
            case .simulated:
                return nil
            }
        case .reconnecting:
            switch connection {
            case .cached:
                return "Reconnecting… Couldn't reach your agents. Showing the latest saved copy; we'll keep trying."
            case .offline:
                return "Reconnecting… Couldn't reach your agents. Nothing has been saved here yet; we'll keep trying."
            case .live, .simulated:
                return "Reconnecting… Live updates are paused. Reconnecting; showing the latest we have."
            }
        case .checkingRegularly:
            return "Checking for changes. Live updates aren't available. We'll check for changes regularly."
        }
    }
}
