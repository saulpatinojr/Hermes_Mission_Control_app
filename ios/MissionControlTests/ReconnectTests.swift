import Combine
import SwiftUI
import UserNotifications
import XCTest
@testable import MissionControl

/// The app's own connection path, run against a scripted computer: opened
/// while nothing answers, opened normally, dropped while open, and refused.
@MainActor
final class ReconnectTests: XCTestCase {
    private let environmentID = "reconnect-test"
    private var streamStates: [EventStreamState] = []
    private var subscription: AnyCancellable?

    override func setUp() async throws {
        ScriptedBridge.reset()
        URLProtocol.registerClass(ScriptedBridge.self)
        streamStates = []
    }

    override func tearDown() async throws {
        subscription = nil
        URLProtocol.unregisterClass(ScriptedBridge.self)
    }

    // MARK: - The three gaps

    func testOpeningWhileNothingAnswersKeepsTryingAndRecoversByItself() async throws {
        ScriptedBridge.answer = .down
        let state = makeState(transport: HeldOpenStream())

        await state.setApplicationIsActive(true)

        XCTAssertEqual(state.connection, .offline)
        XCTAssertEqual(state.eventStreamState, .reconnecting)
        let boardReadsWhileOpening = ScriptedBridge.count(of: "/api/board")

        try await waitUntil("several quiet attempts") {
            ScriptedBridge.count(of: "/api/health") >= 4
        }
        XCTAssertEqual(
            ScriptedBridge.count(of: "/api/board"), boardReadsWhileOpening,
            "Only the health address is asked while nothing answers.")
        XCTAssertFalse(state.isRefreshing)

        ScriptedBridge.answer = .up

        try await waitUntil("live updates without a manual refresh") {
            state.connection == .live && state.eventStreamState == .live
        }
        XCTAssertEqual(state.identityState, .verified)

        await state.setApplicationIsActive(false)
    }

    func testListsThatFailedWhileNothingAnsweredLoadAfterReconnecting() async throws {
        ScriptedBridge.answer = .down
        let state = makeState(transport: HeldOpenStream())
        await state.setApplicationIsActive(true)
        await state.loadAgents()
        await state.loadBoardEvents()
        XCTAssertEqual(state.agentsFeed.status, .offline)
        XCTAssertEqual(state.notificationsFeed.status, .offline)

        ScriptedBridge.answer = .up

        try await waitUntil("agents and recent activity to load again") {
            state.agentsFeed.status == .live && state.notificationsFeed.status == .live
        }
        await state.setApplicationIsActive(false)
    }

    func testANormalStartNeverSaysReconnecting() async throws {
        let state = makeState(transport: HeldOpenStream())

        await state.setApplicationIsActive(true)
        try await waitUntil("live updates") { state.eventStreamState == .live }

        XCTAssertEqual(streamStates, [.off, .connecting, .live])
        await state.setApplicationIsActive(false)
    }

    func testAShortLookAwayKeepsTheConnection() {
        XCTAssertEqual(ApplicationActivity.isActive(in: .active), true)
        XCTAssertNil(ApplicationActivity.isActive(in: .inactive))
        XCTAssertEqual(ApplicationActivity.isActive(in: .background), false)
    }

    // MARK: - What must not change

    func testADroppedConnectionSaysReconnecting() async throws {
        let stream = HeldOpenStream()
        let state = makeState(transport: stream)
        await state.setApplicationIsActive(true)
        try await waitUntil("live updates") { state.eventStreamState == .live }

        stream.drop()
        try await waitUntil("live updates again") {
            self.streamStates.filter { $0 == .live }.count == 2
        }

        XCTAssertEqual(streamStates, [.off, .connecting, .live, .reconnecting, .live])
        await state.setApplicationIsActive(false)
    }

    func testARefusedConnectionStopsAsking() async throws {
        ScriptedBridge.answer = .refused
        let state = makeState(transport: HeldOpenStream())

        await state.setApplicationIsActive(true)

        XCTAssertEqual(state.eventStreamState, .off)
        let requests = ScriptedBridge.requestCount
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(ScriptedBridge.requestCount, requests)
        await state.setApplicationIsActive(false)
    }

    func testLeavingTheAppStopsAsking() async throws {
        ScriptedBridge.answer = .down
        let state = makeState(transport: HeldOpenStream())
        await state.setApplicationIsActive(true)
        XCTAssertEqual(state.eventStreamState, .reconnecting)

        await state.setApplicationIsActive(false)

        XCTAssertEqual(state.eventStreamState, .off)
        // An attempt already on its way may still land; none may follow it.
        try await Task.sleep(nanoseconds: 200_000_000)
        let requests = ScriptedBridge.requestCount
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(ScriptedBridge.requestCount, requests)
    }

    func testOnlyARefusalOrAnUnusableAddressIsNotRetried() {
        XCTAssertFalse(EventStreamSupervisor.isWorthRetrying(BridgeError.http(status: 401, detail: nil)))
        XCTAssertFalse(EventStreamSupervisor.isWorthRetrying(BridgeError.http(status: 403, detail: nil)))
        XCTAssertFalse(EventStreamSupervisor.isWorthRetrying(BridgeError.invalidURL("")))
        XCTAssertTrue(EventStreamSupervisor.isWorthRetrying(BridgeError.http(status: 502, detail: nil)))
        XCTAssertTrue(EventStreamSupervisor.isWorthRetrying(BridgeError.malformed("")))
        XCTAssertTrue(EventStreamSupervisor.isWorthRetrying(URLError(.cannotConnectToHost)))
        XCTAssertTrue(EventStreamSupervisor.isWorthRetrying(URLError(.timedOut)))
    }

    // MARK: - Helpers

    private func makeState(transport: EventStreamTransport) -> AppState {
        let registryStore = RegistryStore(defaults: InMemoryDefaults.isolated())
        registryStore.saveRegistry(EnvironmentRegistry(
            version: 1,
            activeId: environmentID,
            environments: [EnvironmentEntry(
                id: environmentID,
                name: "Example",
                kind: "bridge",
                bridgeUrl: "https://\(ScriptedBridge.host)",
                verifiedCapabilities: nil,
                identity: nil)]))
        registryStore.saveDataSource(.environment(id: environmentID))
        let state = AppState(
            eventStreamTransport: transport,
            localFeatureStore: NativeLocalFeatureStore(defaults: InMemoryDefaults.isolated()),
            pushPreferenceStore: NativePushPreferenceStore(defaults: InMemoryDefaults.isolated()),
            registryStore: registryStore,
            // The simulator's own services answer slowly after a fresh boot
            // (see InMemoryDefaults), so these tests do not ask them.
            notificationCursors: NotificationCursorStore(defaults: InMemoryDefaults.isolated()),
            eventStreamCursors: EventStreamCursorStore(defaults: InMemoryDefaults.isolated()),
            notificationPermission: { .notDetermined },
            savedToken: { _ in "example" },
            reconnectDelay: { _ in 0.02 })
        subscription = state.$eventStreamState.sink { [weak self] value in
            self?.streamStates.append(value)
        }
        return state
    }

    private func waitUntil(
        _ expectation: String,
        timeout: TimeInterval = 20,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for \(expectation).", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

/// Answers the app's requests in place of a computer. Nothing leaves the
/// simulator: only requests for the reserved test host are taken.
private final class ScriptedBridge: URLProtocol, @unchecked Sendable {
    enum Answer {
        case up
        case down
        case refused
    }

    static let host = "reconnect.invalid"
    private static let lock = NSLock()
    private static var currentAnswer = Answer.up
    private static var paths: [String] = []

    static var answer: Answer {
        get { lock.withLock { currentAnswer } }
        set { lock.withLock { currentAnswer = newValue } }
    }

    static var requestCount: Int { lock.withLock { paths.count } }

    static func count(of path: String) -> Int {
        lock.withLock { paths.filter { $0 == path }.count }
    }

    static func reset() {
        lock.withLock {
            currentAnswer = .up
            paths = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == host
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let answer = Self.lock.withLock {
            Self.paths.append(path)
            return Self.currentAnswer
        }
        switch answer {
        case .down:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        case .refused where path != "/api/health":
            respond(status: 401, body: #"{"error":"refused"}"#)
        case .up, .refused:
            if let body = Self.bodies[path] {
                respond(status: 200, body: body)
            } else {
                respond(status: 404, body: #"{"error":"not here"}"#)
            }
        }
    }

    override func stopLoading() {}

    private func respond(status: Int, body: String) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static let bodies = [
        "/api/health": #"{"ok":true,"status":"ok","environment":{"id":"example-id","name":"Example"}}"#,
        "/api/board": #"{"tasks":[]}"#,
        "/api/agents": #"{"ok":true,"agents":[]}"#,
        "/api/events": #"{"ok":true,"events":[]}"#,
        "/api/spine/snapshot": """
        {"ok":true,"stream_id":"example-stream","seq":1,"oldest_seq":1,"head_seq":1,
         "buffer":10,"board":{"tasks":[]},"agents":[]}
        """,
    ]
}

/// A live-update connection that says hello, then stays open with regular
/// signs of life until it is dropped or cancelled.
private final class HeldOpenStream: EventStreamTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var current: AsyncThrowingStream<Data, Error>.Continuation?

    func drop() {
        lock.withLock { current }?.finish()
    }

    func open(_ request: URLRequest) async throws -> EventStreamTransportResponse {
        let (chunks, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        lock.withLock { current = continuation }
        let beat = Task {
            continuation.yield(Data("""
            event: hello
            data: {"stream_id":"example-stream","oldest_seq":1,"head_seq":1,"buffer":10,"after":1}


            """.utf8))
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continuation.yield(Data(": heartbeat 1\n\n".utf8))
            }
        }
        continuation.onTermination = { _ in beat.cancel() }
        return EventStreamTransportResponse(
            statusCode: 200,
            contentType: "text/event-stream",
            chunks: chunks,
            liveness: EventStreamLiveness(),
            cancel: { continuation.finish() })
    }
}
