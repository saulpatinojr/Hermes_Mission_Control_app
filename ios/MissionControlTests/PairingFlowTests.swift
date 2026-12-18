import Foundation
import XCTest
@testable import MissionControl

final class PairingFlowTests: XCTestCase {
    private let fixtureID = String(repeating: "a", count: 32)
    private let fixtureSecret = String(repeating: "S", count: 32)
    private let fixtureCode = String(repeating: "C", count: 22)
    private let fixtureExpiry: Int64 = 1_700_000_120
    private let fixtureIdentity = BridgeIdentity(
        id: "computer-fixture",
        name: "Fixture computer",
        role: "test")

    func testParserAcceptsValidFixtureWithoutChangingCode() throws {
        let encoded = payload()
        let parsed = try PairingPayloadParser.parse(encoded, now: fixtureNow)
        XCTAssertTrue(parsed.baseURL == "https://bridge.example.test", "Address did not match the fixture.")
        XCTAssertTrue(parsed.pairingID == fixtureID, "Pairing identifier did not match the fixture.")
        XCTAssertTrue(parsed.code == fixtureCode, "Pairing code did not match the fixture.")
        XCTAssertTrue(parsed.expiresAt == fixtureExpiry, "Expiry did not match the fixture.")
        XCTAssertTrue(parsed.displayName == "Fixture computer", "Computer name did not match the fixture.")
    }

    func testParserRefusesForeignVersionMalformedAndTruncatedText() {
        assertRefused("plain fixture text", as: .foreign)
        let valid = payload()
        let remainder = String(valid.dropFirst(PairingPayloadParser.prefix.count))
        assertRefused("mc-pair:v2:" + remainder, as: .unsupportedVersion)
        assertRefused("mc-pair:v1:!", as: .malformed)
        assertRefused(String(valid.dropLast()), as: .malformed)
    }

    func testParserRefusesOversizedAndExpiredText() {
        assertRefused(
            PairingPayloadParser.prefix + String(repeating: "A", count: 2_049),
            as: .oversized)
        assertRefused(payload(expiry: 1_699_999_999), as: .expired)
    }

    func testParserRefusesDuplicateUnknownAndMissingFields() {
        let duplicateTop = """
        {"base_url":"https://bridge.example.test","base_url":"https://bridge.example.test",\
        "pairing_id":"\(fixtureID)","code":"\(fixtureCode)","expires_at":\(fixtureExpiry),"labels":{}}
        """
        assertRefused(encodedJSON(duplicateTop), as: .malformed)

        let duplicateLabel = """
        {"base_url":"https://bridge.example.test","pairing_id":"\(fixtureID)",\
        "code":"\(fixtureCode)","expires_at":\(fixtureExpiry),\
        "labels":{"environment_name":"One","environment_name":"Two"}}
        """
        assertRefused(encodedJSON(duplicateLabel), as: .malformed)

        assertRefused(payload(extra: ["unexpected": "fixture"]), as: .malformed)
        for required in ["base_url", "pairing_id", "code", "expires_at", "labels"] {
            assertRefused(payload(omit: [required]), as: .malformed)
        }
        assertRefused(payload(labels: ["unexpected": "fixture"]), as: .malformed)
        assertRefused(payload(extra: ["base_url": 23]), as: .malformed)
        assertRefused(payload(extra: ["pairing_id": 23]), as: .malformed)
        assertRefused(payload(extra: ["code": 23]), as: .malformed)
        assertRefused(payload(extra: ["labels": ["not": "an object"]]), as: .malformed)
        assertRefused(payload(expiry: 1.5), as: .malformed)
        assertRefused(payload(expiry: 1e3), as: .malformed)
        assertRefused(payload(expiry: true), as: .malformed)
        assertRefused(payload(expiry: 0), as: .malformed)
        assertRefused(payload(pairingID: "not-an-id"), as: .malformed)
        assertRefused(payload(code: "short"), as: .malformed)
    }

    func testParserRefusesDisallowedAddressFormsAndPlainTextLabels() {
        for address in [
            "http://bridge.example.test",
            "https://user@bridge.example.test",
            "https://bridge.example.test/?q=fixture",
            "https://bridge.example.test/#fixture",
            "https://bridge.example.test:0",
            "https://192.0.2",
            "https://computer.123",
            "https://bridge.example.test/a/../b",
            "https://bridge.example.test/a//b",
            "https://[not-ipv6]/",
        ] {
            assertRefused(payload(baseURL: address), as: .disallowedAddress)
        }
        let validIPv6 = try? PairingPayloadParser.parse(
            payload(baseURL: "https://[2001:db8::1]:443/base"),
            now: fixtureNow)
        XCTAssertTrue(validIPv6 != nil, "A valid bracketed address was refused.")
        let validIPv4 = try? PairingPayloadParser.parse(
            payload(baseURL: "https://192.0.2.10"),
            now: fixtureNow)
        XCTAssertTrue(validIPv4 != nil, "A valid numeric address was refused.")
        assertRefused(
            payload(labels: ["environment_name": "Line\nBreak"]),
            as: .malformed)
        assertRefused(
            payload(labels: ["environment_name": "\u{202e}hidden"]),
            as: .malformed)
    }

    func testPreparationRefusesExistingAddressOrComputerBeforeNetwork() throws {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        let flow = PairingFlowRunner(transport: transport, now: { fixtureNow })
        let existing = [
            ExistingPairingConnection(
                bridgeURL: "https://BRIDGE.example.test/",
                environmentID: "other-computer"),
        ]
        do {
            _ = try flow.prepare(
                payload(),
                existing: existing)
            XCTFail("An existing address was accepted.")
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == .duplicate, "Duplicate connection was not refused.")
        }
        XCTAssertTrue(
            transport.healthCalls == 0 && transport.claimCalls == 0,
            "Preparing a duplicate made a network call.")
        do {
            _ = try flow.prepare(
                payload(),
                existing: [
                    ExistingPairingConnection(
                        bridgeURL: "https://another.example.test",
                        environmentID: "computer-fixture"),
                ])
            XCTFail("An existing computer identity was accepted.")
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == .duplicate, "Duplicate computer identity was not refused.")
        }
    }

    func testPreparationDoesNotMakeNetworkCallsBeforeExplicitConnect() throws {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        let flow = PairingFlowRunner(transport: transport, now: { fixtureNow })
        let prepared = try flow.prepare(
            payload(),
            existing: [])
        XCTAssertTrue(prepared.pairingID == fixtureID, "Preparation returned the wrong fixture.")
        XCTAssertTrue(
            transport.healthCalls == 0
                && transport.claimCalls == 0
                && transport.collectCalls == 0,
            "Preparing a code made a network call.")
    }

    func testIdentityMismatchBeforeClaimStopsTheFlow() async {
        let other = BridgeIdentity(id: "other-computer", name: "Other computer", role: "test")
        let transport = FakePairingTransport(identity: other)
        do {
            _ = try await runner(transport: transport).run(
                payload: tryPayload(),
                deviceLabel: "My phone")
            XCTFail("A mismatched computer was accepted.")
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == .identityMismatchBeforeClaim, "Mismatch was not refused.")
        } catch {
            XCTFail("The mismatch produced an unexpected result.")
        }
        XCTAssertTrue(
            transport.healthCalls == 1 && transport.claimCalls == 0,
            "Claim was sent before identity was confirmed.")
    }

    func testClaimWaitsThroughGenericRefusalAndCollectsOnce() async {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        transport.collectResponses = [
            response(401, object: ["ok": false]),
            response(200, object: collectBody(scope: "read")),
        ]
        let clock = FixtureClock()
        var waitingUpdates = 0
        do {
            let result = try await runner(transport: transport, clock: clock).run(
                payload: tryPayload(),
                deviceLabel: "My phone",
                onWaiting: { waitingUpdates += 1 })
            XCTAssertTrue(result.scope == "read", "Read access was not preserved.")
            XCTAssertTrue(
                result.deviceID == fixtureID,
                "The collected device identifier did not match the fixture.")
        } catch {
            XCTFail("The approved fixture did not finish.")
        }
        XCTAssertTrue(transport.claimCalls == 1, "The request was claimed more than once.")
        XCTAssertTrue(transport.collectCalls == 2, "Polling did not continue after a generic refusal.")
        XCTAssertTrue(clock.sleeps == [5, 5], "Polling did not use the bounded interval.")
        XCTAssertTrue(waitingUpdates >= 2, "Waiting status was not maintained.")
        XCTAssertTrue(transport.claimedID == fixtureID, "Claim used the wrong fixture identifier.")
        XCTAssertTrue(transport.claimedCode == fixtureCode, "Claim used the wrong fixture code.")
        XCTAssertTrue(transport.claimedLabel == "My phone", "Claim used the wrong device label.")
        XCTAssertTrue(transport.collectedSecret == fixtureSecret, "Collection used the wrong fixture secret.")
    }

    func testClaimReplyRequiresTheExactBridgeFields() async {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        transport.claimResponse = response(200, object: [
            "ok": true,
            "pairing_id": fixtureID,
            "claim_secret": fixtureSecret,
            "state": "claimed",
            "scope": "read",
        ])
        do {
            _ = try await runner(transport: transport).run(
                payload: tryPayload(),
                deviceLabel: "My phone")
            XCTFail("A claim reply with extra fields was accepted.")
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == .claimRefused, "The unexpected claim reply was not refused.")
        } catch {
            XCTFail("The unexpected claim reply produced an unhandled result.")
        }
        XCTAssertTrue(transport.claimCalls == 1, "The request was claimed more than once.")
        XCTAssertTrue(transport.collectCalls == 0, "Collection started after a malformed claim reply.")
    }

    func testCollectReplyRequiresTheExactBridgeFields() async {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        var body = collectBody(scope: "read")
        body["unexpected"] = "fixture"
        transport.collectResponses = [response(200, object: body)]
        do {
            _ = try await runner(transport: transport).run(
                payload: tryPayload(),
                deviceLabel: "My phone")
            XCTFail("A collect reply with extra fields was accepted.")
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == .requestFailed, "The unexpected collect reply was not refused.")
        } catch {
            XCTFail("The unexpected collect reply produced an unhandled result.")
        }
        XCTAssertTrue(transport.collectCalls == 1, "An unexpected collect reply was retried.")
        XCTAssertTrue(transport.healthCalls == 1, "Identity was checked after a refused reply.")
    }

    func testRateLimitRetryAfterIsHonored() async {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        transport.collectResponses = [
            response(429, object: ["ok": false], retryAfter: "11"),
            response(200, object: collectBody(scope: "controls")),
        ]
        let clock = FixtureClock()
        do {
            let result = try await runner(transport: transport, clock: clock).run(
                payload: tryPayload(),
                deviceLabel: "My phone")
            XCTAssertTrue(result.scope == "controls", "Change access was not preserved.")
        } catch {
            XCTFail("The rate-limited fixture did not finish.")
        }
        XCTAssertTrue(clock.sleeps == [5, 11], "The server retry delay was not honored.")
        XCTAssertTrue(transport.collectCalls == 2, "The rate-limited request was not retried once.")
    }

    func testExpiryStopsPollingAtTheDeadline() async {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        transport.collectResponses = [response(401, object: ["ok": false])]
        let clock = FixtureClock(expiry: 10)
        do {
            _ = try await runner(transport: transport, clock: clock).run(
                payload: tryPayload(
                    expiresAt: 110,
                    now: Date(timeIntervalSince1970: 100)),
                deviceLabel: "My phone")
            XCTFail("An expired request was accepted.")
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == .expired, "Expiry did not end the flow.")
        } catch {
            XCTFail("Expiry produced an unexpected result.")
        }
        XCTAssertTrue(transport.collectCalls == 1, "Polling continued after expiry.")
        XCTAssertTrue(clock.date.timeIntervalSince1970 == 110, "The clock advanced past the deadline.")
    }

    func testTimeoutBoundsPollingBeforeAnUnusuallyLongExpiry() async {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        transport.collectResponses = [response(401, object: ["ok": false])]
        let clock = FixtureClock()
        do {
            _ = try await runner(
                transport: transport,
                clock: clock,
                maxWaitInterval: 10).run(
                    payload: tryPayload(
                        expiresAt: 1_700_000_500,
                        now: Date(timeIntervalSince1970: 100)),
                    deviceLabel: "My phone")
            XCTFail("An unusually long wait was not bounded.")
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == .timedOut, "The bounded wait did not time out.")
        } catch {
            XCTFail("The bounded wait produced an unexpected result.")
        }
        XCTAssertTrue(transport.collectCalls == 1, "Polling continued after the timeout.")
        XCTAssertTrue(clock.date.timeIntervalSince1970 == 110, "The timeout exceeded its bound.")
    }

    func testCancellationStopsFurtherCollectPolling() async {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        transport.collectResponses = [response(401, object: ["ok": false])]
        let clock = FixtureClock(cancelOnSleep: 2)
        do {
            _ = try await runner(transport: transport, clock: clock).run(
                payload: tryPayload(),
                deviceLabel: "My phone")
            XCTFail("Cancellation did not stop the flow.")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Cancellation produced an unexpected result.")
        }
        XCTAssertTrue(transport.collectCalls == 1, "Polling continued after cancellation.")
    }

    func testLostCollectReplyIsNotRetried() async {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        transport.collectFails = true
        do {
            _ = try await runner(transport: transport).run(
                payload: tryPayload(),
                deviceLabel: "My phone")
            XCTFail("A lost collect reply was accepted.")
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == .requestFailed, "The lost reply did not end plainly.")
        } catch {
            XCTFail("The lost reply produced an unexpected result.")
        }
        XCTAssertTrue(transport.claimCalls == 1, "The request was claimed more than once.")
        XCTAssertTrue(transport.collectCalls == 1, "A one-time collection was retried.")
    }

    func testStructuralCollectFailureEndsWithoutRetry() async {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        transport.collectResponses = [response(400, object: ["ok": false])]
        do {
            _ = try await runner(transport: transport).run(
                payload: tryPayload(),
                deviceLabel: "My phone")
            XCTFail("A structural refusal was accepted.")
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == .requestFailed, "The refusal did not end plainly.")
        } catch {
            XCTFail("The refusal produced an unexpected result.")
        }
        XCTAssertTrue(transport.collectCalls == 1, "A structural refusal was retried.")
    }

    func testIdentityMismatchAfterCollectDoesNotReturnTheCredential() async {
        let transport = FakePairingTransport(identity: fixtureIdentity)
        transport.healthResponses = [
            PairingHealthResult(ok: true, identity: fixtureIdentity),
            PairingHealthResult(
                ok: true,
                identity: BridgeIdentity(id: "other-computer", name: "Other computer", role: "test")),
        ]
        transport.collectResponses = [response(200, object: collectBody(scope: "read"))]
        do {
            _ = try await runner(transport: transport).run(
                payload: tryPayload(),
                deviceLabel: "My phone")
            XCTFail("A changed computer identity was accepted.")
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == .identityMismatchAfterCollect, "The changed identity was not refused.")
        } catch {
            XCTFail("The changed identity produced an unexpected result.")
        }
        XCTAssertTrue(transport.collectCalls == 1, "Collection was repeated after identity changed.")
    }

    func testReadAndControlsAccessFollowTheExistingVerificationGate() {
        XCTAssertTrue(
            PairingAccessPolicy.requiresViewOnly(scope: "read")
                && !PairingAccessPolicy.canVerifyChanges(scope: "read"),
            "View-only access was not kept view-only.")
        XCTAssertTrue(
            !PairingAccessPolicy.requiresViewOnly(scope: "controls")
                && PairingAccessPolicy.canVerifyChanges(scope: "controls"),
            "Change access skipped the existing verification gate.")
    }

    func testPairingRequestsUseOnlyTheirContractFields() {
        let claim = PairingRequestBody.claim(
            pairingID: fixtureID,
            code: fixtureCode,
            deviceLabel: "My phone")
        XCTAssertTrue(
            Set(claim.keys) == Set(["pairing_id", "code", "device_label"]),
            "Claim request fields did not match the contract.")
        XCTAssertTrue(
            claim["pairing_id"] == fixtureID
                && claim["code"] == fixtureCode
                && claim["device_label"] == "My phone",
            "Claim request values did not match the fixture.")

        let collect = PairingRequestBody.collect(
            pairingID: fixtureID,
            claimSecret: fixtureSecret)
        XCTAssertTrue(
            Set(collect.keys) == Set(["pairing_id", "claim_secret"]),
            "Collect request fields did not match the contract.")
        XCTAssertTrue(
            collect["pairing_id"] == fixtureID
                && collect["claim_secret"] == fixtureSecret,
            "Collect request values did not match the fixture.")
    }

    func testPairedAndLegacyRequestsUseTheirExistingHeaders() throws {
        let legacy = try BridgeClient.makeReadRequest(
            baseURLString: "https://bridge.example.test",
            path: "/api/board",
            token: fixtureSecret)
        XCTAssertTrue(
            legacy.value(forHTTPHeaderField: "X-Bridge-Token") == fixtureSecret,
            "Legacy request header changed.")
        XCTAssertTrue(
            legacy.value(forHTTPHeaderField: "X-Device-Credential") == nil,
            "Legacy request gained a paired header.")

        let pairedRead = try BridgeClient.makeReadRequest(
            baseURLString: "https://bridge.example.test",
            path: "/api/board",
            token: nil,
            deviceCredential: fixtureSecret)
        XCTAssertTrue(
            pairedRead.value(forHTTPHeaderField: "X-Device-Credential") == fixtureSecret,
            "Paired read did not use its required header.")
        XCTAssertTrue(
            pairedRead.value(forHTTPHeaderField: "X-Bridge-Token") == nil,
            "Paired read used the legacy header.")

        let pairedWrite = try BridgeClient.makeWriteRequest(
            baseURLString: "https://bridge.example.test",
            path: "/api/tasks",
            token: "",
            body: [:],
            deviceCredential: fixtureSecret)
        XCTAssertTrue(
            pairedWrite.value(forHTTPHeaderField: "X-Device-Credential") == fixtureSecret,
            "Paired write did not use its required header.")

        let pairedEvents = try BridgeClient.makeSpineEventsRequest(
            baseURLString: "https://bridge.example.test",
            token: "",
            after: 0,
            limit: 10,
            streamID: "fixture-stream",
            deviceCredential: fixtureSecret)
        XCTAssertTrue(
            pairedEvents.value(forHTTPHeaderField: "X-Device-Credential") == fixtureSecret,
            "Paired activity did not use its required header.")
        let pairedAddons = try BridgeClient.makeAddonsRequest(
            baseURLString: "https://bridge.example.test",
            token: "",
            deviceCredential: fixtureSecret)
        XCTAssertTrue(
            pairedAddons.value(forHTTPHeaderField: "X-Device-Credential") == fixtureSecret,
            "Paired add-on reads did not use their required header.")
    }

    func testEventStreamSupportsBothAuthenticationHeaders() throws {
        let legacy = try EventStreamRequestBuilder.makeStreamRequest(
            baseURLString: "https://bridge.example.test",
            token: fixtureSecret,
            cursor: nil)
        XCTAssertTrue(
            legacy.value(forHTTPHeaderField: "X-Bridge-Token") == fixtureSecret,
            "Legacy live-update header changed.")
        let paired = try EventStreamRequestBuilder.makeStreamRequest(
            baseURLString: "https://bridge.example.test",
            token: fixtureSecret,
            cursor: nil,
            authHeaderName: "X-Device-Credential")
        XCTAssertTrue(
            paired.value(forHTTPHeaderField: "X-Device-Credential") == fixtureSecret,
            "Paired live updates did not use the paired header.")
        XCTAssertTrue(
            paired.value(forHTTPHeaderField: "X-Bridge-Token") == nil,
            "Paired live updates used the legacy header.")
    }

    private var fixtureNow: Date {
        Date(timeIntervalSince1970: 1_700_000_000)
    }

    private func payload(
        baseURL: String = "https://bridge.example.test",
        pairingID: String? = nil,
        code: String? = nil,
        expiry: Any = 1_700_000_120,
        labels: [String: Any] = [
            "environment_id": "computer-fixture",
            "environment_name": "Fixture computer",
            "environment_role": "test",
        ],
        omit: Set<String> = [],
        extra: [String: Any] = [:]
    ) -> String {
        var object: [String: Any] = [
            "base_url": baseURL,
            "pairing_id": pairingID ?? fixtureID,
            "code": code ?? fixtureCode,
            "expires_at": expiry,
            "labels": labels,
        ]
        for key in omit { object.removeValue(forKey: key) }
        for (key, value) in extra { object[key] = value }
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return encodedJSON(data)
    }

    private func encodedJSON(_ text: String) -> String {
        encodedJSON(Data(text.utf8))
    }

    private func encodedJSON(_ data: Data) -> String {
        let base64 = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return PairingPayloadParser.prefix + base64
    }

    private func assertRefused(
        _ encoded: String,
        as expected: PairingFlowError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        do {
            _ = try PairingPayloadParser.parse(encoded, now: fixtureNow)
            XCTFail("Invalid fixture was accepted.", file: file, line: line)
        } catch let error as PairingFlowError {
            XCTAssertTrue(error == expected, "Fixture refusal reason was unexpected.", file: file, line: line)
        } catch {
            XCTFail("Fixture produced an unexpected error.", file: file, line: line)
        }
    }

    private func tryPayload(
        expiresAt: Int64 = 1_700_000_120,
        now: Date? = nil
    ) -> PairingPayload {
        try! PairingPayloadParser.parse(
            payload(expiry: expiresAt),
            now: now ?? fixtureNow)
    }

    private func runner(
        transport: FakePairingTransport,
        clock: FixtureClock = FixtureClock(),
        maxWaitInterval: TimeInterval = 600
    ) -> PairingFlowRunner {
        PairingFlowRunner(
            transport: transport,
            now: { clock.date },
            sleep: { try await clock.wait($0) },
            pollInterval: 5,
            maxWaitInterval: maxWaitInterval)
    }

    private func response(
        _ status: Int,
        object: [String: Any],
        retryAfter: String? = nil
    ) -> PairingHTTPResponse {
        PairingHTTPResponse(
            statusCode: status,
            retryAfter: retryAfter,
            body: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
    }

    private func collectBody(scope: String) -> [String: Any] {
        [
            "ok": true,
            "device_id": fixtureID,
            "credential": fixtureSecret,
            "label": "My phone",
            "scope": scope,
        ]
    }
}

private final class FixtureClock {
    var date = Date(timeIntervalSince1970: 100)
    var sleeps: [TimeInterval] = []
    var cancelOnSleep: Int?

    init(expiry: TimeInterval? = nil, cancelOnSleep: Int? = nil) {
        if let expiry {
            date = Date(timeIntervalSince1970: 100)
            self.expiry = 100 + expiry
        }
        self.cancelOnSleep = cancelOnSleep
    }

    private var expiry: TimeInterval?

    func wait(_ seconds: TimeInterval) async throws {
        sleeps.append(seconds)
        if cancelOnSleep == sleeps.count { throw CancellationError() }
        let next = date.addingTimeInterval(seconds)
        if let expiry, next.timeIntervalSince1970 > expiry {
            date = Date(timeIntervalSince1970: expiry)
        } else {
            date = next
        }
    }
}

private final class FakePairingTransport: PairingTransport {
    let defaultIdentity: BridgeIdentity
    var healthResponses: [PairingHealthResult] = []
    var collectResponses: [PairingHTTPResponse] = []
    var claimResponse: PairingHTTPResponse
    var collectFails = false
    private(set) var healthCalls = 0
    private(set) var claimCalls = 0
    private(set) var collectCalls = 0
    private(set) var claimedID: String?
    private(set) var claimedCode: String?
    private(set) var claimedLabel: String?
    private(set) var collectedSecret: String?

    init(identity: BridgeIdentity) {
        defaultIdentity = identity
        claimResponse = PairingHTTPResponse(
            statusCode: 200,
            retryAfter: nil,
            body: Self.json([
                "ok": true,
                "pairing_id": String(repeating: "a", count: 32),
                "claim_secret": String(repeating: "S", count: 32),
                "state": "claimed",
            ]))
    }

    func fetchHealth(baseURL: String) async throws -> PairingHealthResult {
        healthCalls += 1
        if !healthResponses.isEmpty { return healthResponses.removeFirst() }
        return PairingHealthResult(ok: true, identity: defaultIdentity)
    }

    func claim(
        baseURL: String,
        pairingID: String,
        code: String,
        deviceLabel: String
    ) async throws -> PairingHTTPResponse {
        claimCalls += 1
        claimedID = pairingID
        claimedCode = code
        claimedLabel = deviceLabel
        return claimResponse
    }

    func collect(
        baseURL: String,
        pairingID: String,
        claimSecret: String
    ) async throws -> PairingHTTPResponse {
        collectCalls += 1
        collectedSecret = claimSecret
        if collectFails { throw URLError(.networkConnectionLost) }
        guard !collectResponses.isEmpty else {
            return PairingHTTPResponse(statusCode: 401, retryAfter: nil, body: Data())
        }
        return collectResponses.removeFirst()
    }

    private static func json(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
