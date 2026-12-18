import Foundation
import XCTest
@testable import MissionControl

final class NativeAddonsTests: XCTestCase {
    func testNullAndUnknownAddonSourcesStayUnknown() throws {
        let payload: [String: Any] = [
            "ok": true,
            "addons": [],
            "source_status": "unknown",
            "unverified_present_count": 2,
            "enabled": NSNull(),
            "configured": NSNull(),
            "future_field": ["ignored": true]
        ]
        let snapshot = try NativeAddonsSnapshot.map(payload)

        XCTAssertEqual(snapshot.addons?.count, 0)
        XCTAssertTrue(snapshot.sourceIsUnknown)
        XCTAssertTrue(snapshot.officialInstalledAddons.isEmpty)
        XCTAssertEqual(snapshot.unverifiedPresentCount, 2)
    }

    func testMissingDescriptionRemainsAbsent() throws {
        let payload: [String: Any] = [
            "ok": true,
            "addons": [
                [
                    "id": "fixture-addon",
                    "tier": "official",
                    "installed": true,
                    "label": "Fixture add-on",
                    "kind": "tool",
                    "version": "0.1.0"
                ]
            ],
            "source_status": NSNull()
        ]
        let snapshot = try NativeAddonsSnapshot.map(payload)

        XCTAssertTrue(snapshot.sourceIsUnknown)
        XCTAssertNil(snapshot.addons?.first?.description)
        XCTAssertEqual(snapshot.addons?.first?.displayName, "Fixture add-on")
    }

    func testAddonsRequestKeepsAuthenticationInHeader() throws {
        let authMarker = "fixture-auth-marker"
        let request = try BridgeClient.makeAddonsRequest(
            baseURLString: "https://bridge.invalid",
            token: authMarker)

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Bridge-Token"), authMarker)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertFalse(request.url?.absoluteString.contains(authMarker) ?? true)
        XCTAssertEqual(request.url?.path, "/api/addons")
    }

    func testNotFoundMeansUnsupportedApparatus() {
        XCTAssertEqual(NativeAddonsFailure.classify(statusCode: 404), .unsupported)
        XCTAssertEqual(NativeAddonsFailure.classify(statusCode: 401), .unauthorized)
        XCTAssertEqual(NativeAddonsFailure.classify(statusCode: 503), .transient)
    }
}
