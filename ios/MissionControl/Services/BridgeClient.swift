import Foundation

enum BridgeError: Error, CustomStringConvertible {
    case invalidURL(String)
    case invalidRequest(String)
    case http(status: Int, detail: String?)
    case malformed(String)
    case rejected(String)
    case partial(String)

    var description: String {
        switch self {
        case .invalidURL(let message):
            return message
        case .invalidRequest(let message):
            return message
        case .http(let status, let detail):
            if let detail, !detail.isEmpty { return "Bridge returned HTTP \(status): \(detail)" }
            return "Bridge returned HTTP \(status)."
        case .malformed(let message):
            return message
        case .rejected(let message):
            return message
        case .partial(let message):
            return message
        }
    }
}

/// Redirects are never followed for pairing or for a connection the
/// computer approved for this device: a redirect could carry a
/// one-time code, a claim secret, or this device's issued secret to
/// an address other than the one that was confirmed, and the health
/// identity that was checked need not be the server that answers.
/// Refusing the redirect surfaces the 3xx answer itself, which every
/// caller already treats as a failure; the final address is checked
/// as well, in case anything else moves the request. Original
/// connections keep their previous behaviour unchanged.
enum RedirectGuard {
    static func refusesRedirects(for authKind: BridgeAuthKind) -> Bool {
        authKind == .paired
    }

    /// A request already built for an approved device, recognised by
    /// the header that carries its issued secret (the live-updates
    /// transport sees only the request, not the connection).
    static func refusesRedirects(for request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: BridgeAuthKind.paired.headerField) != nil
    }

    /// The answer must come from exactly the address that was asked.
    static func finalURLMatches(requested: URL?, final: URL?) -> Bool {
        guard let requested, let final else { return false }
        return requested == final
    }

    /// The one redirect decision: none is ever followed.
    static func redirectDecision() -> URLRequest? { nil }

    static let delegate = RedirectRefusingDelegate()
}

final class RedirectRefusingDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(RedirectGuard.redirectDecision())
    }
}

/// Port of the web client's `normalizeBaseUrl`: http/https only, plain
/// http only on loopback hosts, no credentials in the URL, no `token`
/// query parameter (the token travels in its own field and header),
/// fragment/query stripped, trailing slashes removed.
func normalizeBridgeURL(_ value: String) throws -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var components = URLComponents(string: trimmed),
          let scheme = components.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = components.host, !host.isEmpty else {
        throw BridgeError.invalidURL("Bridge URL must use http or https.")
    }
    let loopbackHosts = ["localhost", "127.0.0.1", "::1"]
    if scheme == "http" && !loopbackHosts.contains(host.lowercased()) {
        throw BridgeError.invalidURL("Bridge URL must use HTTPS unless the host is localhost, 127.0.0.1, or ::1.")
    }
    if components.user != nil || components.password != nil {
        throw BridgeError.invalidURL("Do not put credentials in the Bridge URL.")
    }
    if let items = components.queryItems, items.contains(where: { $0.name == "token" }) {
        throw BridgeError.invalidURL("Do not put the bridge token in the URL. Use the token field.")
    }
    components.fragment = nil
    components.query = nil
    guard let url = components.url else {
        throw BridgeError.invalidURL("Bridge URL could not be parsed.")
    }
    var normalized = url.absoluteString
    while normalized.hasSuffix("/") { normalized.removeLast() }
    return normalized
}

/// The native app uses these exact write routes. Approve & resume is a
/// client-side sequence of comment then unblock; it has no distinct
/// bridge endpoint. There are deliberately no cancel or complete routes.
enum BridgeWriteRoute {
    static let create = "/api/tasks"

    static func comment(taskID: String) -> String { taskPath(taskID) + "/comment" }
    static func hold(taskID: String) -> String { taskPath(taskID) + "/block" }
    static func unblock(taskID: String) -> String { taskPath(taskID) + "/unblock" }
    static func assign(taskID: String) -> String { taskPath(taskID) + "/assign" }
    static func withdraw(taskID: String) -> String { taskPath(taskID) + "/archive" }
    static func stop(taskID: String) -> String { taskPath(taskID) + "/stop" }
    /// Both answer finished work that waits in review, and nothing else.
    static func approveReview(taskID: String) -> String { taskPath(taskID) + "/approve" }
    static func sendBackReview(taskID: String) -> String { taskPath(taskID) + "/send-back" }

    static func approveAndResume(taskID: String) -> [String] {
        [comment(taskID: taskID), unblock(taskID: taskID)]
    }

    static func all(taskID: String) -> [String] {
        [create, comment(taskID: taskID), hold(taskID: taskID),
         unblock(taskID: taskID), assign(taskID: taskID),
         withdraw(taskID: taskID), stop(taskID: taskID),
         approveReview(taskID: taskID), sendBackReview(taskID: taskID)]
    }

    private static func taskPath(_ taskID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = taskID.addingPercentEncoding(withAllowedCharacters: allowed) ?? taskID
        return "/api/tasks/\(encoded)"
    }
}

enum BridgeReadRoute {
    static let agents = "/api/agents"
    static let pressure = "/api/pressure"
    static let addons = "/api/addons"
    static let spineSnapshot = EventStreamRoute.snapshot
    static let spineStream = EventStreamRoute.stream

    static func spineEvents(after: Int64, limit: Int = 1_000, streamID: String) -> String {
        let boundedLimit = max(1, min(1_000, limit))
        return "/api/spine/events?after=\(after)&limit=\(boundedLimit)&stream_id=\(formEncoded(streamID))"
    }

    static func task(_ taskID: String) -> String { "/api/task/\(component(taskID))" }
    static func runs(_ taskID: String) -> String { task(taskID) + "/runs" }
    static func comments(_ taskID: String) -> String { task(taskID) + "/comments" }
    static func taskOutputs(_ taskID: String) -> String { task(taskID) + "/outputs" }
    static func outputContent(_ taskID: String, outputID: String) -> String {
        taskOutputs(taskID) + "/\(component(outputID))"
    }

    static func outputProvenance(_ taskID: String, outputID: String) -> String {
        outputContent(taskID, outputID: outputID) + "/provenance"
    }

    static func taskEvents(_ taskID: String, limit: Int = 50, before: String? = nil) -> String {
        page(task(taskID) + "/events", limit: limit, before: before)
    }

    static func boardEvents(limit: Int = 50, before: String? = nil) -> String {
        page("/api/events", limit: limit, before: before)
    }

    static func boardOutputs(limit: Int = 100, before: String? = nil) -> String {
        page("/api/outputs", limit: limit, before: before)
    }

    private static func page(_ path: String, limit: Int, before: String?) -> String {
        let boundedLimit = max(1, min(200, limit))
        var query = "limit=\(formEncoded(String(boundedLimit)))"
        if let before {
            query += "&before=\(formEncoded(before))"
        }
        return "\(path)?\(query)"
    }

    private static func formEncoded(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*-._")
        return (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)
            .replacingOccurrences(of: "%20", with: "+")
    }

    private static func component(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// Authenticated bridge client for board reads and the verified Phase 2
/// write routes. Every mutation requires the environment's Keychain token.
struct BridgeClient {
    let baseURLString: String
    /// Which header carries the Keychain secret for this connection.
    /// Original connections keep their header unchanged.
    let authKind: BridgeAuthKind

    init(bridgeUrl: String, authKind: BridgeAuthKind = .legacy) throws {
        baseURLString = try normalizeBridgeURL(bridgeUrl)
        self.authKind = authKind
    }

    /// Pure request builder used by the live POST methods and contract
    /// tests. Create's idempotency key is carried in the required JSON
    /// field, so retrying the same submission returns the original task.
    static func makeWriteRequest(
        baseURLString: String,
        path: String,
        token: String,
        body: [String: Any],
        authKind: BridgeAuthKind = .legacy
    ) throws -> URLRequest {
        let normalized = try normalizeBridgeURL(baseURLString)
        guard let url = URL(string: normalized + path) else {
            throw BridgeError.invalidURL("Bridge URL could not be parsed.")
        }
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw BridgeError.invalidRequest("A bridge token is required for writes.")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(trimmedToken, forHTTPHeaderField: authKind.headerField)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 20
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Pure authenticated read request builder. The token is only a header;
    /// the normalized bridge URL never carries query credentials.
    static func makeReadRequest(
        baseURLString: String,
        path: String,
        token: String?,
        authKind: BridgeAuthKind = .legacy
    ) throws -> URLRequest {
        let normalized = try normalizeBridgeURL(baseURLString)
        guard let url = URL(string: normalized + path) else {
            throw BridgeError.invalidURL("Bridge URL could not be parsed.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 20
        if let token, !token.trimmingCharacters(in: .whitespaces).isEmpty {
            request.setValue(
                token.trimmingCharacters(in: .whitespaces),
                forHTTPHeaderField: authKind.headerField)
        }
        return request
    }

    static func makeSpineEventsRequest(
        baseURLString: String,
        token: String,
        after: Int64,
        limit: Int,
        streamID: String,
        authKind: BridgeAuthKind = .legacy
    ) throws -> URLRequest {
        guard after >= 0, !streamID.isEmpty else {
            throw BridgeError.invalidRequest("A valid activity cursor is required.")
        }
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw BridgeError.invalidRequest("A bridge token is required for recorded activity.")
        }
        return try makeReadRequest(
            baseURLString: baseURLString,
            path: BridgeReadRoute.spineEvents(after: after, limit: limit, streamID: streamID),
            token: trimmedToken,
            authKind: authKind)
    }

    static func makeAddonsRequest(baseURLString: String, token: String, authKind: BridgeAuthKind = .legacy) throws -> URLRequest {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw BridgeError.invalidRequest("A bridge token is required for add-on details.")
        }
        return try makeReadRequest(
            baseURLString: baseURLString,
            path: BridgeReadRoute.addons,
            token: trimmedToken,
            authKind: authKind)
    }

    /// Sends one request. An approved device's requests never follow
    /// a redirect and must be answered by exactly the address that
    /// was asked; an original connection is sent as before.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        if RedirectGuard.refusesRedirects(for: authKind) {
            (data, response) = try await URLSession.shared.data(
                for: request, delegate: RedirectGuard.delegate)
            guard RedirectGuard.finalURLMatches(
                requested: request.url, final: response.url) else {
                throw BridgeError.malformed(
                    "The connection answered from a different address, so its answer was not used.")
            }
        } else {
            (data, response) = try await URLSession.shared.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else {
            throw BridgeError.malformed("Bridge response was not an HTTP response.")
        }
        return (data, http)
    }

    private func fetchJSON(path: String, token: String?) async throws -> Any {
        let request = try Self.makeReadRequest(
            baseURLString: baseURLString,
            path: path,
            token: token,
            authKind: authKind)
        let (data, http) = try await send(request)
        let payload: Any? = try? JSONSerialization.jsonObject(with: data)
        guard (200..<300).contains(http.statusCode) else {
            var detail: String?
            if let record = payload as? [String: Any] {
                detail = record["error"] as? String
            }
            throw BridgeError.http(status: http.statusCode, detail: detail)
        }
        guard let payload else {
            throw BridgeError.malformed("Bridge response was not valid JSON.")
        }
        return payload
    }

    private func postJSON(path: String, token: String, body: [String: Any], operation: String) async throws -> [String: Any] {
        let request = try Self.makeWriteRequest(
            baseURLString: baseURLString,
            path: path,
            token: token,
            body: body,
            authKind: authKind)
        let (data, http) = try await send(request)

        let payload = try? JSONSerialization.jsonObject(with: data)
        guard (200..<300).contains(http.statusCode) else {
            let record = payload as? [String: Any]
            let detail = record?["error"] as? String
                ?? (record?["stop"] as? [String: Any])?["reason"] as? String
            throw BridgeError.http(status: http.statusCode, detail: detail)
        }
        guard let payload, let record = payload as? [String: Any] else {
            throw BridgeError.malformed("Bridge \(operation) response was not a JSON object.")
        }
        guard record["ok"] as? Bool == true else {
            let detail = record["error"] as? String
                ?? (record["stop"] as? [String: Any])?["reason"] as? String
                ?? "The bridge rejected \(operation)."
            throw BridgeError.rejected(detail)
        }
        return record
    }

    // MARK: - Verified write routes

    func createTask(
        title: String,
        assignee: String,
        tenant: String?,
        idempotencyKey: String,
        token: String
    ) async throws -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAssignee = assignee.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKey = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw BridgeError.invalidRequest("A task title is required.") }
        guard !cleanAssignee.isEmpty else { throw BridgeError.invalidRequest("An assignee is required.") }
        guard !cleanKey.isEmpty else { throw BridgeError.invalidRequest("A task idempotency key is required.") }

        var body: [String: Any] = [
            "title": cleanTitle,
            "assignee": cleanAssignee,
            "idempotency_key": cleanKey,
        ]
        if let tenant = tenant?.trimmingCharacters(in: .whitespacesAndNewlines), !tenant.isEmpty {
            body["tenant"] = tenant
        }
        let response = try await postJSON(
            path: BridgeWriteRoute.create, token: token, body: body, operation: "task creation")
        guard let taskID = Self.displayValue(response["task_id"]) ?? Self.displayValue(response["id"]) else {
            throw BridgeError.malformed("Bridge task creation response did not include a task id.")
        }
        return taskID
    }

    func addComment(taskID: String, text: String, token: String) async throws {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { throw BridgeError.invalidRequest("A comment is required.") }
        _ = try await postJSON(
            path: BridgeWriteRoute.comment(taskID: taskID),
            token: token,
            body: ["text": cleanText],
            operation: "comment")
    }

    func holdTask(taskID: String, reason: String, token: String) async throws {
        let cleanReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanReason.isEmpty else { throw BridgeError.invalidRequest("A Hold reason is required.") }
        _ = try await postJSON(
            path: BridgeWriteRoute.hold(taskID: taskID),
            token: token,
            body: ["reason": cleanReason],
            operation: "Hold")
    }

    func unblockTask(taskID: String, token: String) async throws {
        _ = try await postJSON(
            path: BridgeWriteRoute.unblock(taskID: taskID),
            token: token,
            body: [:],
            operation: "unblock")
    }

    /// The bridge has no approve endpoint. Approval is the documented
    /// review-required comment followed by unblock, in that order.
    func approveAndResume(taskID: String, comment: String, token: String) async throws {
        let cleanComment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanComment.isEmpty else {
            throw BridgeError.invalidRequest("An approval comment is required before resuming.")
        }
        let routes = BridgeWriteRoute.approveAndResume(taskID: taskID)
        _ = try await postJSON(
            path: routes[0], token: token, body: ["text": cleanComment], operation: "approval comment")
        do {
            _ = try await postJSON(path: routes[1], token: token, body: [:], operation: "resume")
        } catch {
            throw BridgeError.partial("The approval comment was recorded, but the task could not be resumed: \(error)")
        }
    }

    /// Runs the writes of one answer in order and stops at the first that
    /// fails, saying what had already gone through.
    func send(_ steps: [TaskAnswerStep], taskID: String, token: String) async throws {
        for (index, step) in steps.enumerated() {
            do {
                switch step {
                case .comment(let text):
                    try await addComment(taskID: taskID, text: text, token: token)
                case .unblock:
                    try await unblockTask(taskID: taskID, token: token)
                case .assign(let agent):
                    try await reassignTask(taskID: taskID, assignee: agent, token: token)
                case .approveReview(let text):
                    _ = try await postJSON(
                        path: BridgeWriteRoute.approveReview(taskID: taskID),
                        token: token, body: ["text": text], operation: "approval")
                case .sendBackReview(let text):
                    _ = try await postJSON(
                        path: BridgeWriteRoute.sendBackReview(taskID: taskID),
                        token: token, body: ["text": text], operation: "send back")
                }
            } catch where index > 0 {
                throw BridgeError.partial(
                    "Only part of your answer went through. Your note is saved, but the task still waits. Details: \(error)")
            }
        }
    }

    func reassignTask(taskID: String, assignee: String, token: String) async throws {
        let cleanAssignee = assignee.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAssignee.isEmpty else { throw BridgeError.invalidRequest("An assignee is required.") }
        _ = try await postJSON(
            path: BridgeWriteRoute.assign(taskID: taskID),
            token: token,
            body: ["assignee": cleanAssignee],
            operation: "assignment")
    }

    func withdrawTask(taskID: String, token: String) async throws {
        _ = try await postJSON(
            path: BridgeWriteRoute.withdraw(taskID: taskID),
            token: token,
            body: [:],
            operation: "Withdraw")
    }

    func stopTask(taskID: String, token: String) async throws {
        _ = try await postJSON(
            path: BridgeWriteRoute.stop(taskID: taskID),
            token: token,
            body: [:],
            operation: "Stop")
    }

    /// `GET /api/health` — public by design (counts + identity only).
    func fetchHealth() async throws -> BridgeHealth {
        let payload = try await fetchJSON(path: "/api/health", token: nil)
        guard let record = payload as? [String: Any] else {
            throw BridgeError.malformed("Bridge health response is not an object.")
        }
        let statusText = record["status"] as? String
        let lowered = statusText?.lowercased()
        let badStates = ["error", "failed", "offline", "stopped", "unhealthy"]
        let okFlag = record["ok"] as? Bool
        let ok = okFlag != false && !(lowered.map { badStates.contains($0) } ?? false)

        var counts: [String: Int] = [:]
        if let rawCounts = record["counts"] as? [String: Any] {
            for (key, value) in rawCounts {
                if let number = value as? NSNumber { counts[key] = number.intValue }
            }
        }

        var identity: BridgeIdentity?
        if let environment = record["environment"] as? [String: Any],
           let id = environment["id"] as? String,
           let name = environment["name"] as? String {
            identity = BridgeIdentity(id: id, name: name, role: environment["role"] as? String)
        }

        var health = BridgeHealth(ok: ok, statusText: statusText, taskCounts: counts,
                                  identity: identity, checkedAt: Date())
        health.protocolVersion = BridgeProtocolStatus.reportedVersion(in: record)
        health.taskVerbs = Set(record["task_verbs"] as? [String] ?? [])
        return health
    }

    /// `GET /api/board` — authenticated with the `X-Bridge-Token` header.
    func fetchBoard(token: String) async throws -> [HermesRequest] {
        let payload = try await fetchJSON(path: "/api/board", token: token)
        return try Self.collectTasks(payload).map(Self.mapTask)
    }

    func fetchSpineSnapshot(token: String) async throws -> EventStreamSnapshot {
        let payload = try await fetchJSON(path: BridgeReadRoute.spineSnapshot, token: token)
        return try Self.mapSpineSnapshotResponse(payload)
    }

    func fetchSpineEvents(
        token: String,
        after: Int64,
        limit: Int,
        streamID: String
    ) async throws -> SpineEventsPage {
        let request = try Self.makeSpineEventsRequest(
            baseURLString: baseURLString,
            token: token,
            after: after,
            limit: limit,
            streamID: streamID,
            authKind: authKind)
        let (data, http) = try await send(request)
        let payload: Any? = try? JSONSerialization.jsonObject(with: data)
        guard (200..<300).contains(http.statusCode) else {
            throw BridgeError.http(status: http.statusCode, detail: Self.errorDetail(payload))
        }
        guard let payload else {
            throw BridgeError.malformed("Bridge activity response was not valid JSON.")
        }
        return try Self.mapSpineEventsResponse(payload)
    }

    static func mapSpineEventsResponse(_ payload: Any) throws -> SpineEventsPage {
        guard let root = payload as? [String: Any],
              root["ok"] as? Bool == true,
              let streamID = root["stream_id"] as? String,
              !streamID.isEmpty,
              let oldestSeq = NativeReadJSON.integer(root["oldest_seq"]),
              let headSeq = NativeReadJSON.integer(root["head_seq"]),
              let buffer = NativeReadJSON.count(root["buffer"]),
              let nextAfter = NativeReadJSON.integer(root["next_after"]),
              let hasMore = root["has_more"] as? Bool,
              let rawEvents = root["events"] as? [Any],
              oldestSeq >= 0, headSeq >= 0, nextAfter >= 0 else {
            throw BridgeError.malformed("Bridge activity response was incomplete.")
        }

        var events: [EventStreamRecord] = []
        events.reserveCapacity(rawEvents.count)
        for value in rawEvents {
            guard let event = value as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]),
                  let text = String(data: data, encoding: .utf8) else {
                throw BridgeError.malformed("Bridge activity contained an invalid event.")
            }
            let frame = SSEFrame(id: nil, event: "kanban", data: text, retryMilliseconds: nil)
            switch try EventStreamFrameDecoder.decode(frame) {
            case .event(let record), .heartbeat(let record):
                events.append(record)
            default:
                throw BridgeError.malformed("Bridge activity contained an unsupported event.")
            }
        }
        return SpineEventsPage(
            streamId: streamID,
            oldestSeq: Int64(oldestSeq),
            headSeq: Int64(headSeq),
            buffer: buffer,
            events: events,
            nextAfter: Int64(nextAfter),
            hasMore: hasMore)
    }

    func fetchPressure(token: String) async throws -> NativePressureSnapshot {
        let payload = try await fetchJSON(path: BridgeReadRoute.pressure, token: token)
        return try NativePressureSnapshot.map(payload)
    }

    func fetchAddons(token: String) async throws -> NativeAddonsSnapshot {
        let request = try Self.makeAddonsRequest(baseURLString: baseURLString, token: token, authKind: authKind)
        let (data, http) = try await send(request)
        let payload: Any? = try? JSONSerialization.jsonObject(with: data)
        guard (200..<300).contains(http.statusCode) else {
            throw BridgeError.http(status: http.statusCode, detail: Self.errorDetail(payload))
        }
        guard let payload else {
            throw BridgeError.malformed("Bridge add-on response was not valid JSON.")
        }
        return try NativeAddonsSnapshot.map(payload)
    }

    func getTaskDetail(_ taskID: String, token: String) async throws -> HermesTaskDetail? {
        do {
            let payload = try await fetchJSON(path: BridgeReadRoute.task(taskID), token: token)
            return try Self.mapTaskDetailResponse(statusCode: 200, payload: payload)
        } catch {
            if Self.isHTTP(error, status: 404) { return nil }
            throw error
        }
    }

    func listRuns(taskID: String, token: String) async throws -> [HermesRun] {
        let payload = try await fetchJSON(path: BridgeReadRoute.runs(taskID), token: token)
        return try Self.responseArray(payload, key: "runs", endpoint: "/api/task/:id/runs")
            .enumerated()
            .map { Self.mapRun($0.element, taskID: taskID, index: $0.offset) }
    }

    func listTaskEvents(
        taskID: String,
        token: String,
        limit: Int = 50,
        before: String? = nil
    ) async throws -> HermesTaskEventPage {
        let payload = try await fetchJSON(
            path: BridgeReadRoute.taskEvents(taskID, limit: limit, before: before),
            token: token)
        return try Self.mapTaskEventsResponse(payload: payload, taskID: taskID)
    }

    func listTaskComments(taskID: String, token: String) async throws -> [HermesComment] {
        let payload = try await fetchJSON(path: BridgeReadRoute.comments(taskID), token: token)
        return try Self.responseArray(payload, key: "comments", endpoint: "/api/task/:id/comments")
            .enumerated()
            .map { Self.mapComment($0.element, taskID: taskID, index: $0.offset) }
    }

    func listAgents(token: String, requests: [HermesRequest] = []) async throws -> [HermesAgent] {
        let payload = try await fetchJSON(path: BridgeReadRoute.agents, token: token)
        return try Self.responseArray(payload, key: "agents", endpoint: "/api/agents")
            .map { Self.mapAgent($0, requests: requests) }
    }

    static func mapSpineSnapshotResponse(_ payload: Any) throws -> EventStreamSnapshot {
        guard let record = payload as? [String: Any],
              record["ok"] as? Bool == true,
              let streamId = record["stream_id"] as? String,
              !streamId.isEmpty,
              let sequence = integerValue(record["seq"]),
              let oldest = integerValue(record["oldest_seq"]),
              let head = integerValue(record["head_seq"]),
              let buffer = integerValue(record["buffer"]),
              sequence >= 0, oldest >= 0, head >= 0, buffer >= 0,
              let board = record["board"] as? [String: Any],
              let rawAgents = record["agents"] as? [Any],
              rawAgents.allSatisfy({ $0 is [String: Any] }) else {
            throw BridgeError.malformed("Live update snapshot was incomplete.")
        }
        let tasks = try collectTasks(board).map(mapTask)
        let requests = tasks
        let agents = (rawAgents as! [[String: Any]])
            .map { mapAgent($0, requests: requests) }
        return EventStreamSnapshot(
            streamId: streamId,
            seq: Int64(sequence),
            oldestSeq: Int64(oldest),
            headSeq: Int64(head),
            buffer: buffer,
            tasks: tasks,
            agents: agents)
    }

    func listBoardEvents(token: String, limit: Int = 50, before: String? = nil) async throws -> HermesBoardEventPage {
        let payload = try await fetchJSON(
            path: BridgeReadRoute.boardEvents(limit: limit, before: before),
            token: token)
        return try Self.mapBoardEventsResponse(payload: payload)
    }

    func listBoardOutputs(
        token: String,
        tasks: [HermesRequest],
        runsByTask: [String: [HermesRun]],
        limit: Int = 100,
        before: String? = nil
    ) async throws -> HermesOutputPage {
        let payload = try await fetchJSON(
            path: BridgeReadRoute.boardOutputs(limit: limit, before: before),
            token: token)
        return try Self.mapBoardOutputsResponse(
            statusCode: 200,
            payload: payload,
            tasks: tasks,
            runsByTask: runsByTask)
    }

    func listTaskOutputs(
        taskID: String,
        token: String,
        request: HermesRequest?,
        runs: [HermesRun]
    ) async throws -> [HermesOutput]? {
        do {
            let payload = try await fetchJSON(path: BridgeReadRoute.taskOutputs(taskID), token: token)
            return try Self.mapTaskOutputsResponse(
                statusCode: 200,
                payload: payload,
                taskID: taskID,
                request: request,
                runs: runs)
        } catch {
            if Self.isHTTP(error, status: 404) { return nil }
            throw error
        }
    }

    func getOutputContent(taskID: String, outputID: String, token: String) async throws -> HermesOutputContent {
        do {
            let payload = try await fetchJSON(
                path: BridgeReadRoute.outputContent(taskID, outputID: outputID),
                token: token)
            return try Self.mapOutputContentResponse(statusCode: 200, payload: payload)
        } catch {
            if Self.isHTTP(error, status: 410) {
                return try Self.mapOutputContentResponse(statusCode: 410, payload: nil)
            }
            throw error
        }
    }

    func getOutputProvenance(
        taskID: String,
        outputID: String,
        token: String
    ) async throws -> HermesOutputProvenance? {
        do {
            let payload = try await fetchJSON(
                path: BridgeReadRoute.outputProvenance(taskID, outputID: outputID),
                token: token)
            return try Self.mapOutputProvenanceResponse(statusCode: 200, payload: payload)
        } catch {
            if Self.isHTTP(error, status: 404) || Self.isHTTP(error, status: 410) {
                return nil
            }
            throw error
        }
    }

    static func mapOutputProvenanceResponse(
        statusCode: Int,
        payload: Any?
    ) throws -> HermesOutputProvenance? {
        if statusCode == 404 || statusCode == 410 { return nil }
        guard (200..<300).contains(statusCode) else {
            throw BridgeError.http(status: statusCode, detail: errorDetail(payload))
        }
        guard let payload else {
            throw BridgeError.malformed("Bridge output provenance response is invalid.")
        }
        return try HermesOutputProvenance.map(payload)
    }

    static func mapTaskDetailResponse(statusCode: Int, payload: Any?) throws -> HermesTaskDetail? {
        if statusCode == 404 { return nil }
        guard (200..<300).contains(statusCode) else {
            throw BridgeError.http(status: statusCode, detail: errorDetail(payload))
        }
        guard let record = payload as? [String: Any],
              record["ok"] as? Bool == true,
              let task = record["task"] as? [String: Any] else {
            throw BridgeError.malformed("Bridge task detail response is invalid.")
        }
        let request = try mapTask(task)
        let labels: [(String, String)] = [
            ("priority", "Priority"),
            ("created_by", "Created by"),
            ("workspace_kind", "Workspace type"),
            ("branch_name", "Branch"),
            ("current_step_key", "Current step"),
            ("block_kind", "Block type"),
            ("consecutive_failures", "Consecutive failures"),
        ]
        return HermesTaskDetail(
            request: request,
            parents: stringList(record["parents"]),
            children: stringList(record["children"]),
            result: readableValue(firstValue(task, ["result", "result_text", "output", "output_text"])),
            failureInfo: readableValue(firstValue(task, ["last_failure_error", "failure_info", "failure_reason", "error_message", "error"])),
            blockReason: readableValue(firstValue(task, ["block_reason", "blocked_reason", "block_kind"])),
            taskFields: labels.compactMap { key, label in
                guard let value = readableValue(task[key]) else { return nil }
                return HermesTaskField(label: label, value: value)
            },
            commentCount: integerValue(record["comment_count"]) ?? 0,
            runCount: integerValue(record["run_count"]) ?? 0)
    }

    static func mapOutputContentResponse(statusCode: Int, payload: Any?) throws -> HermesOutputContent {
        if statusCode == 410 {
            return HermesOutputContent(
                content: nil, preview: nil, truncated: false,
                previewTruncated: false, metadataOnly: false, missing: true)
        }
        guard (200..<300).contains(statusCode) else {
            throw BridgeError.http(status: statusCode, detail: errorDetail(payload))
        }
        guard let record = payload as? [String: Any],
              record["ok"] as? Bool == true,
              record.keys.contains("content"),
              record.keys.contains("preview"),
              let truncated = record["truncated"] as? Bool,
              let previewTruncated = record["preview_truncated"] as? Bool,
              let metadataOnly = record["metadata_only"] as? Bool else {
            throw BridgeError.malformed("Bridge output content response is invalid.")
        }
        guard isOptionalString(record["content"]), isOptionalString(record["preview"]) else {
            throw BridgeError.malformed("Bridge output content response is invalid.")
        }
        return HermesOutputContent(
            content: optionalString(record["content"]),
            preview: optionalString(record["preview"]),
            truncated: truncated,
            previewTruncated: previewTruncated,
            metadataOnly: metadataOnly,
            missing: false)
    }

    static func mapBoardOutputsResponse(
        statusCode: Int,
        payload: Any?,
        tasks: [HermesRequest],
        runsByTask: [String: [HermesRun]]
    ) throws -> HermesOutputPage {
        guard (200..<300).contains(statusCode) else {
            throw BridgeError.http(status: statusCode, detail: errorDetail(payload))
        }
        guard let payload,
              let record = payload as? [String: Any] else {
            throw BridgeError.malformed("Bridge board outputs response is invalid.")
        }
        let records = try responseArray(payload, key: "outputs", endpoint: "/api/outputs")
        let cursor = record["next_before"]
        if cursor == nil || (!(cursor is NSNull) && !(cursor is String)) {
            throw BridgeError.malformed("Bridge outputs cursor is invalid.")
        }
        return HermesOutputPage(
            outputs: try mapOutputs(records, tasks: tasks, runsByTask: runsByTask),
            nextBefore: cursor as? String)
    }

    static func mapTaskEventsResponse(payload: Any, taskID: String) throws -> HermesTaskEventPage {
        guard let record = payload as? [String: Any] else {
            throw BridgeError.malformed("Bridge task events response is invalid.")
        }
        let records = try responseArray(payload, key: "events", endpoint: "/api/task/:id/events")
        let cursor = try eventCursor(record["next_before"], message: "Bridge task events cursor is invalid.")
        return HermesTaskEventPage(
            events: records.enumerated().map { mapTaskEvent($0.element, taskID: taskID, index: $0.offset) },
            nextBefore: cursor)
    }

    static func mapBoardEventsResponse(payload: Any) throws -> HermesBoardEventPage {
        guard let record = payload as? [String: Any] else {
            throw BridgeError.malformed("Bridge board events response is invalid.")
        }
        let records = try responseArray(payload, key: "events", endpoint: "/api/events")
        let cursor = try eventCursor(record["next_before"], message: "Bridge board events cursor is invalid.")
        return HermesBoardEventPage(
            events: try records.map(mapBoardEvent),
            nextBefore: cursor)
    }

    static func mapTaskOutputsResponse(
        statusCode: Int,
        payload: Any?,
        taskID: String,
        request: HermesRequest?,
        runs: [HermesRun]
    ) throws -> [HermesOutput]? {
        if statusCode == 404 { return nil }
        guard (200..<300).contains(statusCode) else {
            throw BridgeError.http(status: statusCode, detail: errorDetail(payload))
        }
        guard let payload else {
            throw BridgeError.malformed("Bridge task outputs response is invalid.")
        }
        let records = try responseArray(payload, key: "outputs", endpoint: "/api/task/:id/outputs")
        return try mapOutputs(
            records,
            tasks: request.map { [$0] } ?? [],
            runsByTask: [taskID: runs])
    }

    private static func responseArray(_ payload: Any, key: String, endpoint: String) throws -> [[String: Any]] {
        guard let record = payload as? [String: Any], record["ok"] as? Bool == true,
              let values = record[key] as? [Any],
              values.allSatisfy({ $0 is [String: Any] }) else {
            throw BridgeError.malformed("Bridge \(endpoint) response is invalid.")
        }
        return values as! [[String: Any]]
    }

    private static func mapRun(_ run: [String: Any], taskID: String, index: Int) -> HermesRun {
        let rawStatus = (nonEmptyString(firstValue(run, ["status", "outcome", "state"])) ?? "").lowercased()
        let status: HermesRunStatus
        switch rawStatus {
        case "queued", "pending": status = .queued
        case "running", "in_progress", "active": status = .running
        case "succeeded", "success", "done", "completed": status = .succeeded
        case "failed", "error", "gave_up", "worker_lost": status = .failed
        case "cancelled", "canceled": status = .cancelled
        default: status = .unknown
        }
        return HermesRun(
            id: displayValue(firstValue(run, ["id", "run_id"])) ?? "\(taskID)-run-\(index + 1)",
            requestId: displayValue(firstValue(run, ["request_id", "task_id", "requestId"])) ?? taskID,
            status: status,
            profile: displayValue(run["profile"]),
            startedAt: timestampString(firstValue(run, ["started_at", "startedAt", "created_at", "createdAt"])) ?? "",
            finishedAt: timestampString(firstValue(run, ["ended_at", "finished_at", "finishedAt", "completed_at", "completedAt"])),
            summary: readableValue(run["summary"]),
            error: readableValue(run["error"]))
    }

    private static func mapComment(_ value: [String: Any], taskID: String, index: Int) -> HermesComment {
        HermesComment(
            id: displayValue(value["id"]) ?? "\(taskID)-comment-\(index + 1)",
            author: displayValue(firstValue(value, ["author", "created_by", "profile", "user"])) ?? "Unknown",
            body: nonEmptyString(firstValue(value, ["body", "content", "text"])) ?? "",
            createdAt: timestampString(firstValue(value, ["created_at", "createdAt", "timestamp"])) ?? "")
    }

    private static func mapTaskEvent(_ value: [String: Any], taskID: String, index: Int) -> HermesTaskEvent {
        let payload = value["payload"]
        let payloadRecord = payload as? [String: Any] ?? [:]
        let messageValue = firstValue(value, ["message", "summary", "description", "body", "details"])
            ?? firstValue(payloadRecord, ["message", "summary", "description", "text", "detail"])
            ?? payload
        return HermesTaskEvent(
            id: displayValue(value["id"]) ?? "\(taskID)-event-\(index + 1)",
            eventId: integerValue(value["id"]),
            taskId: displayValue(firstValue(value, ["task_id", "request_id", "taskId"])) ?? taskID,
            type: nonEmptyString(firstValue(value, ["event_type", "kind", "type", "action"])) ?? "update",
            actor: displayValue(firstValue(value, ["actor", "author", "profile", "user"]))
                ?? displayValue(firstValue(payloadRecord, ["actor", "author", "profile", "agent"]))
                ?? "System",
            message: readableValue(messageValue) ?? "Task activity recorded.",
            createdAt: timestampString(firstValue(value, ["created_at", "createdAt", "timestamp"])) ?? "",
            payloadText: serializePayload(payload))
    }

    private static func mapBoardEvent(_ value: [String: Any]) throws -> HermesBoardEvent {
        guard let eventID = integerValue(value["id"]) else {
            throw BridgeError.malformed("Bridge board event has an invalid numeric id.")
        }
        let taskID = displayValue(firstValue(value, ["task_id", "request_id", "taskId"])) ?? "unknown"
        let event = mapTaskEvent(value, taskID: taskID, index: 0)
        return HermesBoardEvent(
            eventId: eventID,
            taskId: taskID,
            taskTitle: nonEmptyString(value["task_title"]) ?? taskID,
            taskStatus: nonEmptyString(value["task_status"]) ?? "",
            type: event.type,
            actor: event.actor,
            message: event.message,
            createdAt: event.createdAt,
            payloadText: event.payloadText)
    }

    static func mapAgent(_ value: [String: Any], requests: [HermesRequest]) -> HermesAgent {
        let profile = value["profile"] as? [String: Any] ?? [:]
        let name = displayValue(value["profile"]) ?? nonEmptyString(value["name"]) ?? "unknown"
        let runningRequest = requests.first { $0.assignee == name && $0.status == .running }
        let reportedState = nonEmptyString(value["state"])
            .flatMap { NativeAgentState(rawValue: $0.lowercased()) }
        let recentTaskRecord: AgentRecentTaskRecord? = {
            guard let rawTask = value["recent_task"] else { return nil }
            if rawTask is NSNull { return .noTask }
            guard let task = rawTask as? [String: Any],
                  nonEmptyString(task["id"]) != nil else {
                return .unavailable
            }
            return .available
        }()
        let recentTask: AgentRecentTask? = {
            guard let task = value["recent_task"] as? [String: Any],
                  let taskID = nonEmptyString(task["id"]) else {
                return nil
            }
            let status = nonEmptyString(task["status"])
                .flatMap { HermesRequestStatus(rawValue: $0.lowercased()) }
            return AgentRecentTask(id: taskID, status: status)
        }()
        return HermesAgent(
            name: name,
            role: nonEmptyString(firstValue(profile, ["role", "title"])) ?? "Bridge agent",
            description: nonEmptyString(profile["description"]) ?? "Profile supplied by the Desktop bridge.",
            availability: runningRequest == nil ? "available" : "busy",
            currentRequestId: runningRequest?.id,
            runCount: integerValue(value["runs"]),
            doneCount: integerValue(value["done"]),
            failedCount: integerValue(value["failed"]),
            lastActive: timestampString(firstValue(value, ["last_active", "lastActive"])),
            reportedState: reportedState,
            recentTask: recentTask,
            recentTaskRecord: recentTaskRecord,
            idleSince: reportedState == .idle ? timestampString(value["idle_since"]) : nil)
    }

    private static func mapOutputs(
        _ values: [[String: Any]],
        tasks: [HermesRequest],
        runsByTask: [String: [HermesRun]]
    ) throws -> [HermesOutput] {
        try values.map { value in
            guard let id = nonEmptyString(value["id"]),
                  let taskID = nonEmptyString(value["task_id"]),
                  let title = nonEmptyString(value["title"]),
                  let kindText = nonEmptyString(value["kind"]),
                  let kind = HermesOutputKind(rawValue: kindText),
                  let contentType = nonEmptyString(value["content_type"]),
                  let createdAt = timestampString(value["created_at"]),
                  let available = value["available"] as? Bool else {
                throw BridgeError.malformed("Bridge output item is invalid.")
            }
            let runID = displayValue(value["run_id"])
            let size: Int?
            if value["size"] is NSNull || value["size"] == nil {
                size = nil
            } else if let valueSize = integerValue(value["size"]), valueSize >= 0 {
                size = valueSize
            } else {
                throw BridgeError.malformed("Bridge output size is invalid.")
            }
            let task = tasks.first { $0.id == taskID }
            let run = runID.flatMap { wantedRunID in
                runsByTask[taskID]?.first { $0.id == wantedRunID }
            }
            return HermesOutput(
                id: id,
                taskId: taskID,
                runId: runID,
                title: title,
                producingAgent: run?.profile ?? task?.assignee ?? "Unknown",
                status: task?.status == .done ? .ready : .draft,
                kind: kind,
                contentType: contentType,
                size: size,
                createdAt: createdAt,
                available: available)
        }
    }

    private static func firstValue(_ record: [String: Any], _ keys: [String]) -> Any? {
        for key in keys where record[key] != nil && !(record[key] is NSNull) {
            return record[key]
        }
        return nil
    }

    private static func readableValue(_ value: Any?) -> String? {
        if let string = nonEmptyString(value) { return string }
        if let number = value as? NSNumber { return number.stringValue }
        if let record = value as? [String: Any] {
            return nonEmptyString(record["message"])
                ?? nonEmptyString(record["text"])
                ?? serializePayload(record)
        }
        return nil
    }

    private static func serializePayload(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        if let string = value as? String { return string }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
            return ""
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func stringList(_ value: Any?) -> [String] {
        guard let values = value as? [Any] else { return [] }
        return values.compactMap { displayValue($0) }
    }

    private static func eventCursor(_ value: Any?, message: String) throws -> String? {
        guard let value, !(value is NSNull) else { return nil }
        guard value is String || value is NSNumber,
              let cursor = displayValue(value) else {
            throw BridgeError.malformed(message)
        }
        return cursor
    }

    private static func integerValue(_ value: Any?) -> Int? {
        if let string = value as? String { return Int(string) }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    private static func optionalString(_ value: Any?) -> String? {
        if value == nil || value is NSNull { return nil }
        return value as? String
    }

    private static func isOptionalString(_ value: Any?) -> Bool {
        value == nil || value is NSNull || value is String
    }

    private static func errorDetail(_ payload: Any?) -> String? {
        guard let record = payload as? [String: Any] else { return nil }
        return nonEmptyString(record["error"])
    }

    private static func isHTTP(_ error: Error, status: Int) -> Bool {
        guard let bridgeError = error as? BridgeError,
              case let .http(actualStatus, _) = bridgeError else { return false }
        return actualStatus == status
    }

    // MARK: - Board payload mapping (port of `collectTasks` / `mapBridgeTask`)

    static func collectTasks(_ payload: Any) throws -> [[String: Any]] {
        if let array = payload as? [Any] {
            guard array.allSatisfy({ $0 is [String: Any] }) else {
                throw BridgeError.malformed("Bridge board contains an invalid task entry.")
            }
            return array as! [[String: Any]]
        }
        guard let record = payload as? [String: Any] else {
            throw BridgeError.malformed("Bridge board response is not an object or task list.")
        }
        for key in ["tasks", "items"] {
            if let array = record[key] as? [Any] {
                return try collectTasks(array)
            }
        }
        for key in ["data", "board", "result"] {
            if let nested = record[key] {
                if let tasks = try? collectTasks(nested) { return tasks }
            }
        }
        if let columns = record["columns"] as? [Any] {
            var tasks: [[String: Any]] = []
            for column in columns {
                guard let column = column as? [String: Any] else {
                    throw BridgeError.malformed("Bridge board contains an invalid column.")
                }
                let status = nonEmptyString(column["status"]) ?? nonEmptyString(column["name"])
                let items = (column["tasks"] as? [Any]) ?? (column["items"] as? [Any]) ?? []
                guard items.allSatisfy({ $0 is [String: Any] }) else {
                    throw BridgeError.malformed("Bridge board contains an invalid task entry.")
                }
                for item in items as! [[String: Any]] {
                    var task = item
                    if task["status"] == nil, let status { task["status"] = status }
                    tasks.append(task)
                }
            }
            return tasks
        }
        if let columns = record["columns"] as? [String: Any] {
            var tasks: [[String: Any]] = []
            for (status, items) in columns {
                guard let items = items as? [Any], items.allSatisfy({ $0 is [String: Any] }) else {
                    throw BridgeError.malformed("Bridge board contains an invalid status column.")
                }
                for item in items as! [[String: Any]] {
                    var task = item
                    if task["status"] == nil { task["status"] = status }
                    tasks.append(task)
                }
            }
            return tasks
        }
        throw BridgeError.malformed("Bridge /api/board response did not contain a task list.")
    }

    static func mapTask(_ task: [String: Any]) throws -> HermesRequest {
        guard let statusText = nonEmptyString(task["status"])?.lowercased(),
              let status = HermesRequestStatus(rawValue: statusText) else {
            throw BridgeError.malformed("Bridge task has an unsupported status.")
        }
        guard let id = displayValue(task["id"]), let title = nonEmptyString(task["title"]) else {
            throw BridgeError.malformed("Bridge task is missing its id or title.")
        }
        let assignee = displayValue(task["assignee"] ?? task["profile"] ?? task["assignedTo"] ?? task["agent"])
            ?? profileName(task)
            ?? "unassigned"
        let tenant = displayValue(task["tenant"]) ?? "default"
        let timestamps = task["timestamps"] as? [String: Any] ?? [:]
        let createdAt = timestampString(task["createdAt"])
            ?? timestampString(task["created_at"])
            ?? timestampString(task["timestamp"])
            ?? timestampString(timestamps["createdAt"])
            ?? timestampString(timestamps["created_at"])
            ?? timestampString(timestamps["created"])
            ?? timestampString(task["updatedAt"])
            ?? timestampString(task["updated_at"])
            ?? ""
        let body = nonEmptyString(task["body"])
            ?? nonEmptyString(task["description"])
            ?? nonEmptyString(task["details"])
            ?? ""
        return HermesRequest(id: id, title: title, body: body, status: status,
                             assignee: assignee, tenant: tenant, createdAt: createdAt)
    }

    private static func profileName(_ task: [String: Any]) -> String? {
        if let profile = task["profile"] as? [String: Any] {
            if let name = nonEmptyString(profile["name"]) { return name }
            if let display = nonEmptyString(profile["displayName"]) { return display }
        }
        if let assignee = task["assignee"] as? [String: Any] {
            if let name = nonEmptyString(assignee["name"]) { return name }
            if let display = nonEmptyString(assignee["displayName"]) { return display }
            if let profile = assignee["profile"] as? [String: Any] {
                if let name = nonEmptyString(profile["name"]) { return name }
                if let display = nonEmptyString(profile["displayName"]) { return display }
            }
        }
        return nil
    }

    static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func displayValue(_ value: Any?) -> String? {
        if let string = nonEmptyString(value) { return string }
        if let number = value as? NSNumber { return number.stringValue }
        if let record = value as? [String: Any] {
            return nonEmptyString(record["name"])
                ?? nonEmptyString(record["displayName"])
                ?? nonEmptyString(record["profileName"])
                ?? nonEmptyString(record["id"])
                ?? displayValue(record["profile"])
        }
        return nil
    }

    static func timestampString(_ value: Any?) -> String? {
        if let string = nonEmptyString(value) { return string }
        if let number = value as? NSNumber {
            let raw = number.doubleValue
            let milliseconds = raw < 10_000_000_000 ? raw * 1000 : raw
            let date = Date(timeIntervalSince1970: milliseconds / 1000.0)
            return ISO8601DateFormatter().string(from: date)
        }
        return nil
    }
}
