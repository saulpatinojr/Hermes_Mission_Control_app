import XCTest
@testable import MissionControl

final class BridgeProtocolTests: XCTestCase {
    private func record(_ json: String) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        return try XCTUnwrap(object as? [String: Any])
    }

    func testReportedVersionReadsAWholeNumberOfAtLeastOne() throws {
        XCTAssertEqual(BridgeProtocolStatus.reportedVersion(in: try record(#"{"ok": true, "protocol_version": 1}"#)), 1)
        XCTAssertEqual(BridgeProtocolStatus.reportedVersion(in: try record(#"{"protocol_version": 7}"#)), 7)
        XCTAssertEqual(BridgeProtocolStatus.reportedVersion(in: try record(#"{"protocol_version": 2.0}"#)), 2)
    }

    func testMissingOrMalformedVersionIsNoVersion() throws {
        let payloads = [
            #"{}"#,
            #"{"protocol_version": null}"#,
            #"{"protocol_version": "1"}"#,
            #"{"protocol_version": true}"#,
            #"{"protocol_version": false}"#,
            #"{"protocol_version": 0}"#,
            #"{"protocol_version": -1}"#,
            #"{"protocol_version": 1.5}"#,
            #"{"protocol_version": 1e30}"#,
            #"{"protocol_version": [1]}"#,
            #"{"protocolVersion": 1}"#,
        ]
        for payload in payloads {
            XCTAssertNil(BridgeProtocolStatus.reportedVersion(in: try record(payload)), payload)
        }
    }

    func testMatchingVersionIsCompatibleWithNothingToSay() {
        let status = BridgeProtocolStatus.classify(reported: BridgeProtocolStatus.supportedVersion)
        XCTAssertEqual(status.state, .compatible)
        XCTAssertNil(status.notice)
        XCTAssertEqual(status.versionLabel, "1 (this app expects 1)")
    }

    func testUnversionedConnectionIsOlderAndStillExpectedToWork() {
        let status = BridgeProtocolStatus.classify(reported: nil)
        XCTAssertEqual(status.state, .connectionOlder)
        XCTAssertNil(status.reported)
        XCTAssertEqual(status.versionLabel, "not reported (this app expects 1)")
        let notice = status.notice ?? ""
        XCTAssertTrue(notice.contains("older software"))
        XCTAssertTrue(notice.contains("should still work"))
    }

    func testLowerVersionIsOlderAndHigherVersionIsNewer() {
        XCTAssertEqual(BridgeProtocolStatus.classify(reported: 2, supported: 3).state, .connectionOlder)
        let newer = BridgeProtocolStatus.classify(reported: BridgeProtocolStatus.supportedVersion + 1)
        XCTAssertEqual(newer.state, .connectionNewer)
        XCTAssertEqual(newer.reported, 2)
        XCTAssertTrue((newer.notice ?? "").contains("Update the app"))
    }

    func testAdviceNeverCarriesAVersionNumberTokenOrAddress() {
        for reported in [nil, 1, 2, 99] as [Int?] {
            let notice = BridgeProtocolStatus.classify(reported: reported, supported: 2).notice ?? ""
            XCTAssertNil(notice.rangeOfCharacter(from: .decimalDigits), notice)
            XCTAssertFalse(notice.lowercased().contains("token"))
            XCTAssertFalse(notice.lowercased().contains("http"))
        }
    }
}
