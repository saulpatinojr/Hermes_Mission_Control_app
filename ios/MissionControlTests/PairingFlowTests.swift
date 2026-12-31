import XCTest
@testable import MissionControl

/// The connecting flow, end to end, with synthetic codes only, an
/// injected clock, and a stub transport: no real network, no real
/// waiting, and no code or secret ever printed in a failure (secret
/// comparisons use XCTAssertTrue, never an equality that would echo
/// both sides).
final class PairingFlowTests: XCTestCase {

    // MARK: Fixtures

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let pairingId = "0123456789abcdef0123456789abcdef"
    private let deviceId = "fedcba9876543210fedcba9876543210"
    private let code = String(repeating: "A", count: 22)
    private let claimSecret = String(repeating: "B", count: 43)
    private let issuedSecret = String(repeating: "C", count: 43)
    private let labels = "{\"environment_id\":\"env-1\",\"environment_name\":\"Home\",\"environment_role\":\"primary\"}"

    private func payloadJSON(
        baseURL: String = "https://bridge.example.test",
        id: String? = nil,
        codeText: String? = nil,
        expires: String = "1800000120",
        labelsText: String? = nil
    ) -> String {
        "{\"base_url\":\"\(baseURL)\",\"pairing_id\":\"\(id ?? pairingId)\","
            + "\"code\":\"\(codeText ?? code)\",\"expires_at\":\(expires),"
            + "\"labels\":\(labelsText ?? labels)}"
    }

    private func encode(_ json: String) -> String {
        var encoded = Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        while encoded.hasSuffix("=") { encoded.removeLast() }
        return "mc-pair:v1:" + encoded
    }

    private func validCode(
        baseURL: String = "https://bridge.example.test",
        expires: String = "1800000120",
        labelsText: String? = nil
    ) -> String {
        encode(payloadJSON(baseURL: baseURL, expires: expires, labelsText: labelsText))
    }

    private func expectProblem(_ expected: PairingProblem, _ text: String) {
        do {
            _ = try PairingPayloadParser.parse(text, now: now)
            XCTFail("expected the code to be refused")
        } catch let problem as PairingProblem {
            XCTAssertEqual(problem, expected)
        } catch {
            XCTFail("expected a plain-words problem")
        }
    }

    // MARK: Reading a code

    func testValidCodeWithLabels() throws {
        let offer = try PairingPayloadParser.parse(validCode(), now: now)
        XCTAssertEqual(offer.baseURL, "https://bridge.example.test")
        XCTAssertEqual(offer.labels.environmentId, "env-1")
        XCTAssertEqual(offer.labels.environmentName, "Home")
        XCTAssertEqual(offer.labels.environmentRole, "primary")
        XCTAssertEqual(offer.expiresAt, Date(timeIntervalSince1970: 1_800_000_120))
        XCTAssertTrue(offer.code == code)
        XCTAssertTrue(offer.pairingId == pairingId)
    }

    func testValidCodeShapes() throws {
        for address in [
            "https://bridge.example.test:8443",
            "https://bridge.example.test/hermes/",
            "https://bridge.example.test/a%20b",
            "https://192.0.2.10:8791",
            "https://[2001:db8::1]:8791",
            "https://[::ffff:192.0.2.1]",
            "https://localhost",
        ] {
            let offer = try PairingPayloadParser.parse(
                validCode(baseURL: address, labelsText: "{}"), now: now)
            XCTAssertEqual(offer.baseURL, address)
            XCTAssertTrue(offer.labels.isEmpty)
        }
    }

    func testForeignAndWrongVersion() {
        expectProblem(.notAPairingCode, "https://example.test/some-qr")
        expectProblem(.notAPairingCode, "")
        expectProblem(.unsupportedVersion, "mc-pair:v2:" + String(repeating: "A", count: 40))
        expectProblem(.unsupportedVersion, "mc-pair:")
    }

    func testMalformedCodes() {
        expectProblem(.codeMalformed, "mc-pair:v1:")
        expectProblem(.codeMalformed, "mc-pair:v1:not+base64/url=")
        expectProblem(.codeMalformed, "mc-pair:v1:A")
        expectProblem(.codeMalformed, encode("not json"))
        expectProblem(.codeMalformed, encode("[1,2,3]"))
        expectProblem(.codeMalformed, encode(payloadJSON() + " extra"))
        // Truncated in the middle of the JSON.
        expectProblem(.codeMalformed, String(validCode().dropLast(24)))
    }

    func testOversizedCode() {
        expectProblem(
            .codeTooLarge,
            "mc-pair:v1:" + String(repeating: "A", count: 2_100))
    }

    func testDuplicateUnknownAndMissingFields() {
        let duplicate = "{\"base_url\":\"https://bridge.example.test\","
            + "\"base_url\":\"https://other.example.test\","
            + "\"pairing_id\":\"\(pairingId)\",\"code\":\"\(code)\","
            + "\"expires_at\":1800000120,\"labels\":{}}"
        expectProblem(.codeMalformed, encode(duplicate))
        let duplicateLabel = payloadJSON(
            labelsText: "{\"environment_name\":\"Home\",\"environment_name\":\"Away\"}")
        expectProblem(.codeMalformed, encode(duplicateLabel))
        let unknown = String(payloadJSON().dropLast()) + ",\"scope\":\"controls\"}"
        expectProblem(.codeMalformed, encode(unknown))
        let missing = "{\"base_url\":\"https://bridge.example.test\","
            + "\"pairing_id\":\"\(pairingId)\",\"expires_at\":1800000120,\"labels\":{}}"
        expectProblem(.codeMalformed, encode(missing))
        expectProblem(
            .codeMalformed,
            encode(payloadJSON(labelsText: "{\"owner\":\"someone\"}")))
        expectProblem(.codeMalformed, encode(payloadJSON(labelsText: "[]")))
        expectProblem(.codeMalformed, encode(payloadJSON(labelsText: "null")))
    }

    func testExpiryShapes() {
        expectProblem(.codeExpired, validCode(expires: "1800000000"))
        expectProblem(.codeExpired, validCode(expires: "1799999999"))
        for expires in ["0", "-5", "1800000120.0", "1.8e9", "\"1800000120\"",
                        "true", "9007199254740992", "01800000120"] {
            expectProblem(.codeMalformed, encode(payloadJSON(expires: expires)))
        }
    }

    func testRefusedAddresses() {
        for address in [
            "http://bridge.example.test",
            "https://user:pass@bridge.example.test",
            "https://bridge.example.test/?x=1",
            "https://bridge.example.test/#part",
            "https://bridge.example.test\\\\path",  // one backslash once the JSON is read
            "https://bridge.example.test:",
            "https://bridge.example.test:0443",
            "https://bridge.example.test:65536",
            "https://bridge.example.test:0",
            "https://example.123",
            "https://example.0x1f",
            "https://999.1.1.1",
            "https://192.0.2",
            "https://01.2.3.4",
            "https://[bridge.example.test]",
            "https://[2001:db8:::1]",
            "https://bridge.example.test//a",
            "https://bridge.example.test/a/../b",
            "https://bridge.example.test/%2e%2e",
            "https://bridge.example.test/a%2fb",
            "https://bridge.example.test/a%zz",
            "https://bridge.example.test/a b",
            "https://-bridge.example.test",
            "https://bridge-.example.test",
            "https://bridge..example.test",
            "HTTPS://bridge.example.test",
            "https://",
            "https://bridge.example.test/<script>",
        ] {
            expectProblem(.addressNotAllowed, validCode(baseURL: address))
        }
    }

    func testBadIdCodeAndLabels() {
        expectProblem(.codeMalformed, encode(payloadJSON(id: "0123456789ABCDEF0123456789ABCDEF")))
        expectProblem(.codeMalformed, encode(payloadJSON(id: "abc")))
        expectProblem(.codeMalformed, encode(payloadJSON(codeText: "short")))
        expectProblem(
            .codeMalformed,
            encode(payloadJSON(codeText: String(repeating: "A", count: 129))))
        expectProblem(
            .codeMalformed,
            encode(payloadJSON(labelsText: "{\"environment_name\":\"  \"}")))
        expectProblem(
            .codeMalformed,
            encode(payloadJSON(
                labelsText: "{\"environment_name\":\"\(String(repeating: "x", count: 65))\"}")))
        expectProblem(
            .codeMalformed,
            encode(payloadJSON(labelsText: "{\"environment_name\":\"Ho\\u0001me\"}")))
        expectProblem(
            .codeMalformed,
            encode(payloadJSON(labelsText: "{\"environment_name\":\"Ho\\u202eme\"}")))
    }

    func testProblemMessagesArePlainAndPayloadFree() {
        let problems: [PairingProblem] = [
            .notAPairingCode, .unsupportedVersion, .codeTooLarge, .codeMalformed,
            .addressNotAllowed, .codeExpired, .duplicateConnection,
            .invalidDeviceLabel, .identityMismatch, .identityChangedAfterApproval,
            .finishedButNotSaved, .refused, .badRequest, .unreachable,
            .unexpectedAnswer, .timedOut, .cancelled,
        ]
        for problem in problems {
            let message = problem.plainMessage
            XCTAssertFalse(message.isEmpty)
            XCTAssertFalse(message.contains(code))
            for jargon in ["token", "scope", "handshake", "credential", "payload"] {
                XCTAssertFalse(message.lowercased().contains(jargon))
            }
        }
    }

    func testDeviceLabelRule() {
        XCTAssertEqual(PairingPayloadParser.cleanedDeviceLabel("  Test phone "), "Test phone")
        XCTAssertNil(PairingPayloadParser.cleanedDeviceLabel("   "))
        XCTAssertNil(PairingPayloadParser.cleanedDeviceLabel(String(repeating: "x", count: 65)))
        XCTAssertNotNil(PairingPayloadParser.cleanedDeviceLabel(String(repeating: "x", count: 64)))
        XCTAssertNil(PairingPayloadParser.cleanedDeviceLabel("bad\u{202E}name"))
    }
}

// MARK: - Stub transport and clock

private struct StubStep {
    var response: PairingHTTPResponse?

    static func answer(
        status: Int, body: String, retryAfter: TimeInterval? = nil
    ) -> StubStep {
        StubStep(response: PairingHTTPResponse(
            statusCode: status, body: Data(body.utf8),
            retryAfterSeconds: retryAfter))
    }

    static var networkFailure: StubStep { StubStep(response: nil) }
}

private final class StubTransport: PairingTransport {
    private var steps: [StubStep]
    private(set) var requests: [URLRequest] = []

    init(_ steps: [StubStep]) { self.steps = steps }

    var paths: [String] { requests.map { $0.url?.path ?? "" } }

    func send(_ request: URLRequest) async throws -> PairingHTTPResponse {
        requests.append(request)
        guard !steps.isEmpty else { throw URLError(.badServerResponse) }
        guard let response = steps.removeFirst().response else {
            throw URLError(.cannotConnectToHost)
        }
        return response
    }
}

private final class FakeClock {
    var current: Date
    var sleeps: [TimeInterval] = []
    var cancelOnSleep = false

    init(_ start: Date) { current = start }
}

extension PairingFlowTests {

    private func makeSession(
        _ steps: [StubStep]
    ) -> (session: PairingSession, transport: StubTransport, clock: FakeClock) {
        let transport = StubTransport(steps)
        let clock = FakeClock(now)
        var engine = PairingEngine()
        engine.transport = transport
        engine.now = { clock.current }
        engine.sleep = { seconds in
            if clock.cancelOnSleep { throw CancellationError() }
            clock.sleeps.append(seconds)
            clock.current = clock.current.addingTimeInterval(seconds)
        }
        engine.isCancelled = { false }
        return (PairingSession(engine: engine), transport, clock)
    }

    private func health(
        id: String = "env-1", name: String = "Home", role: String = "primary"
    ) -> StubStep {
        .answer(status: 200, body: "{\"ok\":true,\"service\":\"mission-control-bridge\","
            + "\"counts\":{},\"environment\":{\"id\":\"\(id)\",\"name\":\"\(name)\","
            + "\"role\":\"\(role)\"}}")
    }

    private var claimOK: StubStep {
        .answer(status: 200, body: "{\"ok\":true,\"pairing_id\":\"\(pairingId)\","
            + "\"claim_secret\":\"\(claimSecret)\",\"state\":\"claimed\"}")
    }

    private func collectOK(scope: String = "read") -> StubStep {
        .answer(status: 200, body: "{\"ok\":true,\"device_id\":\"\(deviceId)\","
            + "\"credential\":\"\(issuedSecret)\",\"label\":\"Test phone\","
            + "\"scope\":\"\(scope)\"}")
    }

    private var refused: StubStep {
        .answer(status: 401, body: "{\"ok\":false,\"error\":\"pairing collect refused\"}")
    }

    private func problem(
        _ operation: () async throws -> PairingSuccess
    ) async -> PairingProblem? {
        do {
            _ = try await operation()
            return nil
        } catch let problem as PairingProblem {
            return problem
        } catch {
            return nil
        }
    }

    private func entry(
        address: String = "https://bridge.example.test",
        identity: BridgeIdentity? = nil,
        pairing: PairedDeviceMetadata? = nil
    ) -> EnvironmentEntry {
        EnvironmentEntry(
            id: "local-1", name: "Saved", kind: "bridge", bridgeUrl: address,
            verifiedCapabilities: nil, identity: identity, pairing: pairing)
    }

    // MARK: Confirm first

    func testReadingACodeNeverTouchesTheNetwork() throws {
        let (session, transport, _) = makeSession([])
        let confirmation = try session.submit(text: validCode() + "\n", existing: [])
        XCTAssertEqual(confirmation.computerName, "Home")
        XCTAssertEqual(confirmation.address, "https://bridge.example.test")
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testDuplicateConnectionRefusedBeforeClaiming() {
        let (session, transport, _) = makeSession([])
        // Same address, spelled differently.
        XCTAssertThrowsError(try session.submit(
            text: validCode(),
            existing: [entry(address: "https://Bridge.Example.Test:443/")])) { error in
            XCTAssertEqual(error as? PairingProblem, .duplicateConnection)
        }
        // Same computer identity at a different address.
        XCTAssertThrowsError(try session.submit(
            text: validCode(),
            existing: [entry(
                address: "https://other.example.test",
                identity: BridgeIdentity(id: "env-1", name: "Home", role: nil))])) { error in
            XCTAssertEqual(error as? PairingProblem, .duplicateConnection)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testFixableDeviceNameKeepsTheOffer() async throws {
        let (session, transport, _) = makeSession(
            [health(), claimOK, collectOK(), health()])
        try session.submit(text: validCode(), existing: [])
        let failure = await problem {
            try await session.confirm(deviceLabel: "   ", existing: [])
        }
        XCTAssertEqual(failure, .invalidDeviceLabel)
        XCTAssertTrue(transport.requests.isEmpty)
        let success = try await session.confirm(deviceLabel: "Test phone", existing: [])
        XCTAssertEqual(success.metadata.scope, .read)
    }

    // MARK: Claim, wait, collect

    func testViewOnlyConnectionWaitsOnGenericRefusal() async throws {
        let (session, transport, clock) = makeSession(
            [health(), claimOK, refused, refused, collectOK(), health()])
        try session.submit(text: validCode(), existing: [])
        let success = try await session.confirm(deviceLabel: "Test phone", existing: [])

        XCTAssertEqual(success.address, "https://bridge.example.test")
        XCTAssertEqual(success.suggestedName, "Home")
        XCTAssertEqual(success.identity?.id, "env-1")
        XCTAssertEqual(success.metadata.deviceId, deviceId)
        XCTAssertEqual(success.metadata.label, "Test phone")
        XCTAssertEqual(success.metadata.scope, .read)
        XCTAssertEqual(success.metadata.authKind, .paired)
        XCTAssertTrue(success.issuedSecret == issuedSecret)
        XCTAssertEqual(clock.sleeps, [5, 5])
        XCTAssertEqual(transport.paths, [
            "/api/health", "/api/pairing/claim", "/api/pairing/collect",
            "/api/pairing/collect", "/api/pairing/collect", "/api/health",
        ])

        // Exactly the frozen request fields, and no sign-in header on
        // the unauthenticated pairing routes.
        let claimBody = try XCTUnwrap(transport.requests[1].httpBody)
        let claimFields = try XCTUnwrap(
            JSONSerialization.jsonObject(with: claimBody) as? [String: String])
        XCTAssertEqual(Set(claimFields.keys), ["pairing_id", "code", "device_label"])
        XCTAssertEqual(claimFields["device_label"], "Test phone")
        XCTAssertTrue(claimFields["code"] == code)
        let collectBody = try XCTUnwrap(transport.requests[2].httpBody)
        let collectFields = try XCTUnwrap(
            JSONSerialization.jsonObject(with: collectBody) as? [String: String])
        XCTAssertEqual(Set(collectFields.keys), ["pairing_id", "claim_secret"])
        for request in transport.requests {
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Bridge-Token"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Device-Credential"))
        }

        // The offer is gone: a second confirm cannot collect again.
        let again = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(again, .codeMalformed)
        XCTAssertEqual(transport.requests.count, 6)
    }

    func testChangesApprovedConnection() async throws {
        let (session, _, _) = makeSession(
            [health(), claimOK, collectOK(scope: "controls"), health()])
        try session.submit(text: validCode(), existing: [])
        let success = try await session.confirm(deviceLabel: "Test phone", existing: [])
        XCTAssertEqual(success.metadata.scope, .controls)
    }

    func testIdentityMismatchBeforeClaimSendsNothingElse() async throws {
        let (session, transport, _) = makeSession([health(id: "env-2")])
        try session.submit(text: validCode(), existing: [])
        let failure = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(failure, .identityMismatch)
        XCTAssertEqual(transport.paths, ["/api/health"])
    }

    func testMissingIdentityCannotMatchLabels() async throws {
        let bare = StubStep.answer(status: 200, body: "{\"ok\":true,\"counts\":{}}")
        let (session, transport, _) = makeSession([bare])
        try session.submit(text: validCode(), existing: [])
        let failure = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(failure, .identityMismatch)
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testIdentityChangedAfterApprovalSavesNothing() async throws {
        let (session, _, _) = makeSession(
            [health(), claimOK, collectOK(), health(id: "env-2")])
        try session.submit(text: validCode(), existing: [])
        let failure = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(failure, .identityChangedAfterApproval)
    }

    func testUnlabelledCodeStillPinsTheComputer() async throws {
        let (session, _, _) = makeSession(
            [health(), claimOK, collectOK(), health(id: "env-2", name: "Elsewhere")])
        try session.submit(text: validCode(labelsText: "{}"), existing: [])
        let failure = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(failure, .identityChangedAfterApproval)
    }

    func testRateLimitWaitsAsTold() async throws {
        let limited = StubStep.answer(
            status: 429, body: "{\"ok\":false,\"error\":\"too many pairing requests\"}",
            retryAfter: 17)
        let (session, _, clock) = makeSession(
            [health(), limited, claimOK, limited, collectOK(), health()])
        try session.submit(text: validCode(), existing: [])
        _ = try await session.confirm(deviceLabel: "Test phone", existing: [])
        XCTAssertEqual(clock.sleeps, [17, 17])
    }

    func testWaitingStopsAtExpiry() async throws {
        let (session, transport, clock) = makeSession(
            [health(), claimOK, refused, refused, refused])
        try session.submit(text: validCode(expires: "1800000012"), existing: [])
        let failure = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(failure, .timedOut)
        XCTAssertEqual(clock.sleeps, [5, 5])
        XCTAssertEqual(transport.requests.count, 5)
    }

    func testCancellationStopsPolling() async throws {
        let (session, transport, clock) = makeSession([health(), claimOK, refused])
        clock.cancelOnSleep = true
        try session.submit(text: validCode(), existing: [])
        let failure = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(failure, .cancelled)
        XCTAssertEqual(transport.requests.count, 3)
    }

    func testRefusalsAndFailuresEndCleanly() async throws {
        // Claim refused, claim unreadable, computer unreachable.
        let cases: [([StubStep], PairingProblem)] = [
            ([health(), refused], .refused),
            ([health(), .answer(status: 400, body: "{}")], .badRequest),
            ([.networkFailure], .unreachable),
            ([health(), claimOK, .answer(status: 400, body: "{}")], .badRequest),
        ]
        for (steps, expected) in cases {
            let (session, _, _) = makeSession(steps)
            try session.submit(text: validCode(), existing: [])
            let failure = await problem {
                try await session.confirm(deviceLabel: "Test phone", existing: [])
            }
            XCTAssertEqual(failure, expected)
        }
    }

    func testLostCollectReplyIsNeverRetried() async throws {
        let (session, transport, _) = makeSession(
            [health(), claimOK, .networkFailure])
        try session.submit(text: validCode(), existing: [])
        let failure = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(failure, .unreachable)
        XCTAssertEqual(transport.requests.count, 3)
    }

    func testRepliesMustMatchTheFrozenContract() async throws {
        // Claim replies: state missing, an extra field, wrong state.
        let badClaims = [
            "{\"ok\":true,\"pairing_id\":\"\(pairingId)\",\"claim_secret\":\"\(claimSecret)\"}",
            "{\"ok\":true,\"pairing_id\":\"\(pairingId)\",\"claim_secret\":\"\(claimSecret)\",\"state\":\"claimed\",\"scope\":\"read\"}",
            "{\"ok\":true,\"pairing_id\":\"\(pairingId)\",\"claim_secret\":\"\(claimSecret)\",\"state\":\"offered\"}",
            "{\"ok\":false,\"pairing_id\":\"\(pairingId)\",\"claim_secret\":\"\(claimSecret)\",\"state\":\"claimed\"}",
        ]
        for body in badClaims {
            let (session, _, _) = makeSession([health(), .answer(status: 200, body: body)])
            try session.submit(text: validCode(), existing: [])
            let failure = await problem {
                try await session.confirm(deviceLabel: "Test phone", existing: [])
            }
            XCTAssertEqual(failure, .unexpectedAnswer)
        }
        // A collect reply granting something unknown saves nothing.
        let (session, _, _) = makeSession(
            [health(), claimOK, collectOK(scope: "admin")])
        try session.submit(text: validCode(), existing: [])
        let failure = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(failure, .finishedButNotSaved)
    }

    // MARK: Access honesty

    func testViewOnlyCanNeverChangeAnything() {
        let full = HermesCapabilities.effective(
            verified: .contractBaseline, identityState: .verified)
        let viewOnly = HermesCapabilities.applyingPairedAccess(.read, to: full)
        XCTAssertTrue(viewOnly.requests.read)
        for action in NativeWriteAction.allCases {
            XCTAssertFalse(viewOnly.allows(action))
        }
        XCTAssertFalse(viewOnly.push.subscribe)
    }

    func testApprovalForChangesAloneEnablesNothing() {
        // Fresh entry, nothing verified yet: read posture stands.
        let fresh = HermesCapabilities.effective(verified: nil, identityState: .verified)
        let approved = HermesCapabilities.applyingPairedAccess(.controls, to: fresh)
        for action in NativeWriteAction.allCases {
            XCTAssertFalse(approved.allows(action))
        }
        // After the existing checking and enablement, changes work.
        let full = HermesCapabilities.effective(
            verified: .contractBaseline, identityState: .verified)
        let enabled = HermesCapabilities.applyingPairedAccess(.controls, to: full)
        XCTAssertTrue(enabled.allows(.create))
        XCTAssertFalse(enabled.push.subscribe)
        // An original connection is untouched.
        XCTAssertEqual(HermesCapabilities.applyingPairedAccess(nil, to: full), full)
    }

    // MARK: Headers and stored record

    func testPairedAndLegacyHeaders() throws {
        let paired = try BridgeClient.makeReadRequest(
            baseURLString: "https://bridge.example.test", path: "/api/board",
            token: issuedSecret, authKind: .paired)
        XCTAssertTrue(paired.value(forHTTPHeaderField: "X-Device-Credential") == issuedSecret)
        XCTAssertNil(paired.value(forHTTPHeaderField: "X-Bridge-Token"))

        let legacy = try BridgeClient.makeReadRequest(
            baseURLString: "https://bridge.example.test", path: "/api/board",
            token: "original-secret")
        XCTAssertEqual(legacy.value(forHTTPHeaderField: "X-Bridge-Token"), "original-secret")
        XCTAssertNil(legacy.value(forHTTPHeaderField: "X-Device-Credential"))

        let write = try BridgeClient.makeWriteRequest(
            baseURLString: "https://bridge.example.test", path: "/api/tasks",
            token: issuedSecret, body: [:], authKind: .paired)
        XCTAssertTrue(write.value(forHTTPHeaderField: "X-Device-Credential") == issuedSecret)
        XCTAssertNil(write.value(forHTTPHeaderField: "X-Bridge-Token"))

        let stream = try EventStreamRequestBuilder.makeStreamRequest(
            baseURLString: "https://bridge.example.test", token: issuedSecret,
            cursor: nil, authKind: .paired)
        XCTAssertTrue(stream.value(forHTTPHeaderField: "X-Device-Credential") == issuedSecret)
        XCTAssertNil(stream.value(forHTTPHeaderField: "X-Bridge-Token"))
    }

    func testStoredRecordHoldsOnlyMetadata() throws {
        let metadata = PairedDeviceMetadata(
            deviceId: deviceId, label: "Test phone", scope: .read, authKind: .paired)
        let paired = entry(pairing: metadata)
        XCTAssertEqual(paired.authKind, .paired)
        XCTAssertEqual(entry().authKind, .legacy)

        let registry = EnvironmentRegistry(version: 1, activeId: nil, environments: [paired])
        let data = try JSONEncoder().encode(registry)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(issuedSecret))
        let decoded = try JSONDecoder().decode(EnvironmentRegistry.self, from: data)
        XCTAssertEqual(decoded.environments.first?.pairing, metadata)
    }

    func testRegistrySavedBeforePairingStillLoads() throws {
        let old = "{\"version\":1,\"activeId\":null,\"environments\":["
            + "{\"id\":\"local-1\",\"name\":\"Saved\",\"kind\":\"bridge\","
            + "\"bridgeUrl\":\"https://bridge.example.test\"}]}"
        let decoded = try JSONDecoder().decode(
            EnvironmentRegistry.self, from: Data(old.utf8))
        XCTAssertEqual(decoded.environments.count, 1)
        XCTAssertNil(decoded.environments.first?.pairing)
        XCTAssertEqual(decoded.environments.first?.authKind, .legacy)
    }

    // MARK: Redirects are never followed

    func testRedirectGuardDecisions() throws {
        XCTAssertNil(RedirectGuard.redirectDecision())
        XCTAssertTrue(RedirectGuard.refusesRedirects(for: .paired))
        XCTAssertFalse(RedirectGuard.refusesRedirects(for: .legacy))

        let asked = URL(string: "https://bridge.example.test/api/board")
        XCTAssertTrue(RedirectGuard.finalURLMatches(requested: asked, final: asked))
        XCTAssertFalse(RedirectGuard.finalURLMatches(
            requested: asked,
            final: URL(string: "https://elsewhere.example.test/api/board")))
        XCTAssertFalse(RedirectGuard.finalURLMatches(
            requested: asked,
            final: URL(string: "https://bridge.example.test/api/other")))
        XCTAssertFalse(RedirectGuard.finalURLMatches(requested: asked, final: nil))
        XCTAssertFalse(RedirectGuard.finalURLMatches(requested: nil, final: asked))

        // The live-updates transport sees only the request, so an
        // approved device is recognised by its header alone.
        let paired = try EventStreamRequestBuilder.makeStreamRequest(
            baseURLString: "https://bridge.example.test", token: issuedSecret,
            cursor: nil, authKind: .paired)
        XCTAssertTrue(RedirectGuard.refusesRedirects(for: paired))
        let legacy = try EventStreamRequestBuilder.makeStreamRequest(
            baseURLString: "https://bridge.example.test", token: "original-secret",
            cursor: nil)
        XCTAssertFalse(RedirectGuard.refusesRedirects(for: legacy))
    }

    func testRedirectAnswerNeverClaimsOrCollects() async throws {
        // A refused redirect surfaces its 3xx answer itself.
        let moved = StubStep.answer(status: 302, body: "{}")
        let (first, firstTransport, _) = makeSession([moved])
        try first.submit(text: validCode(), existing: [])
        let healthFailure = await problem {
            try await first.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(healthFailure, .unreachable)
        XCTAssertEqual(firstTransport.paths, ["/api/health"])

        let (second, secondTransport, _) = makeSession(
            [health(), .answer(status: 307, body: "{}")])
        try second.submit(text: validCode(), existing: [])
        let claimFailure = await problem {
            try await second.confirm(deviceLabel: "Test phone", existing: [])
        }
        XCTAssertEqual(claimFailure, .unexpectedAnswer)
        XCTAssertEqual(secondTransport.paths, ["/api/health", "/api/pairing/claim"])
    }

    // MARK: A known computer is refused before claiming

    func testIdentityReportedByHealthBlocksClaiming() async throws {
        // The code names no computer, and the address is an alias:
        // only the health answer reveals this is a saved connection.
        let saved = entry(
            address: "https://other.example.test",
            identity: BridgeIdentity(id: "env-1", name: "Home", role: nil))
        let (session, transport, _) = makeSession([health()])
        try session.submit(text: validCode(labelsText: "{}"), existing: [saved])
        let failure = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [saved])
        }
        XCTAssertEqual(failure, .duplicateConnection)
        XCTAssertEqual(transport.paths, ["/api/health"])
    }

    func testEmptyHealthNameStillPinsAndBlocksTheIdentity() async throws {
        let nameless = health(name: "")
        let saved = entry(
            address: "https://other.example.test",
            identity: BridgeIdentity(id: "env-1", name: "Home", role: nil))
        let (blocked, blockedTransport, _) = makeSession([nameless])
        try blocked.submit(text: validCode(labelsText: "{}"), existing: [saved])
        let failure = await problem {
            try await blocked.confirm(deviceLabel: "Test phone", existing: [saved])
        }
        XCTAssertEqual(failure, .duplicateConnection)
        XCTAssertEqual(blockedTransport.paths, ["/api/health"])

        // With nothing saved, the id is kept even without a name, so
        // later checks cannot be skipped for want of one.
        let (session, _, _) = makeSession(
            [nameless, claimOK, collectOK(), nameless])
        try session.submit(text: validCode(labelsText: "{}"), existing: [])
        let success = try await session.confirm(deviceLabel: "Test phone", existing: [])
        XCTAssertEqual(success.identity?.id, "env-1")
        XCTAssertEqual(success.identity?.name, "My computer")
    }

    func testIdentityAppearingAfterApprovalIsNotSaved() async throws {
        let bare = StubStep.answer(status: 200, body: "{\"ok\":true,\"counts\":{}}")
        let saved = entry(
            address: "https://other.example.test",
            identity: BridgeIdentity(id: "env-1", name: "Home", role: nil))
        let (session, _, _) = makeSession([bare, claimOK, collectOK(), health()])
        try session.submit(text: validCode(labelsText: "{}"), existing: [saved])
        let failure = await problem {
            try await session.confirm(deviceLabel: "Test phone", existing: [saved])
        }
        XCTAssertEqual(failure, .duplicateConnection)
    }

    // MARK: Viewing-only documents, and notifications

    func testViewOnlyChecksGainDocumentsAndNothingElse() {
        let report = NativeReadVerificationReport(
            environmentID: "local-1",
            results: NativeReadProbe.allCases.map {
                NativeReadProbeResult(probe: $0, outcome: .passed("ok"))
            })
        let metadata = PairedDeviceMetadata(
            deviceId: deviceId, label: "Test phone", scope: .read, authKind: .paired)
        let enabled = NativeCapabilityPosture.enable(
            entry(pairing: metadata), report: report, verifiedAt: "2026-12-15T00:00:00Z")
        let stored = enabled.verifiedCapabilities?.flags
        XCTAssertEqual(stored?.outputs.list, true)
        XCTAssertEqual(stored?.outputs.preview, true)
        XCTAssertEqual(stored?.push.subscribe, false)
        for action in NativeWriteAction.allCases {
            XCTAssertEqual(stored?.allows(action), false)
        }

        // Effective, with the identity verified: documents show,
        // changes and notifications stay off.
        let effective = HermesCapabilities.applyingPairedAccess(
            .read,
            to: HermesCapabilities.effective(
                verified: stored, identityState: .verified))
        XCTAssertTrue(effective.outputs.list)
        XCTAssertTrue(effective.outputs.preview)
        XCTAssertFalse(effective.outputs.approve)
        XCTAssertFalse(effective.push.subscribe)
        for action in NativeWriteAction.allCases {
            XCTAssertFalse(effective.allows(action))
        }

        // An unverified identity still hides documents, as for every
        // connection.
        let unverified = HermesCapabilities.effective(
            verified: stored, identityState: .unverified)
        XCTAssertFalse(unverified.outputs.list)
        XCTAssertFalse(unverified.outputs.preview)

        // Approval for changes keeps its existing path, without
        // notifications.
        let controls = PairedDeviceMetadata(
            deviceId: deviceId, label: "Test phone", scope: .controls, authKind: .paired)
        let controlsEnabled = NativeCapabilityPosture.enable(
            entry(pairing: controls), report: report, verifiedAt: "2026-12-15T00:00:00Z")
        XCTAssertEqual(controlsEnabled.verifiedCapabilities?.flags.allows(.create), true)
        XCTAssertEqual(controlsEnabled.verifiedCapabilities?.flags.outputs.list, true)
        XCTAssertEqual(controlsEnabled.verifiedCapabilities?.flags.push.subscribe, false)
    }

    func testApprovedDeviceUsesItsOwnSecretForNotifications() throws {
        let register = NativePushRegistrationBody(
            deviceToken: "synthetic-device-token", platform: .ios,
            topic: "example.test", preferences: NativePushNotificationPreferences(),
            showTaskNames: false)
        let unregister = NativePushUnregistrationBody(
            deviceToken: "synthetic-device-token", platform: .ios, topic: "example.test")

        let requests = [
            try NativePushRegistrationClient.makeRegisterRequest(
                baseURLString: "https://bridge.example.test",
                bridgeToken: issuedSecret, body: register, authKind: .paired),
            try NativePushRegistrationClient.makeUnregisterRequest(
                baseURLString: "https://bridge.example.test",
                bridgeToken: issuedSecret, body: unregister, authKind: .paired),
        ]
        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "DELETE"])
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Device-Credential"), issuedSecret)
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Bridge-Token"))
            XCTAssertEqual(request.url?.absoluteString, "https://bridge.example.test/api/push/subscription")
        }

        // A bridge from before this answers an approved device with 403,
        // and one that removed the device answers with 401.
        typealias Client = NativePushRegistrationClient
        XCTAssertTrue(Client.isUnsupported(statusCode: 403, authKind: .paired))
        XCTAssertFalse(Client.isUnsupported(statusCode: 403, authKind: .legacy))
        XCTAssertTrue(Client.isUnsupported(statusCode: 501, authKind: .legacy))
        XCTAssertTrue(Client.isAlreadyRemoved(statusCode: 401, authKind: .paired))
        XCTAssertFalse(Client.isAlreadyRemoved(statusCode: 401, authKind: .legacy))

        // An original connection is unchanged.
        let legacy = try NativePushRegistrationClient.makeUnregisterRequest(
            baseURLString: "https://bridge.example.test",
            bridgeToken: "original-secret", body: unregister)
        XCTAssertEqual(legacy.httpMethod, "DELETE")
        XCTAssertEqual(legacy.value(forHTTPHeaderField: "X-Bridge-Token"), "original-secret")
        XCTAssertNil(legacy.value(forHTTPHeaderField: "X-Device-Credential"))
    }
}
