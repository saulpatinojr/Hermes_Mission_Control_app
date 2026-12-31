import Foundation

enum EventStreamState: Equatable {
    case off
    /// A normal start that has no answer yet.
    case connecting
    case live
    /// A lost connection, or an attempt that failed.
    case reconnecting
    case checkingRegularly
}

struct EventStreamCursor: Codable, Equatable {
    var seq: Int64
    var streamId: String
    var bridgeIdentityId: String?
    var updatedAt: String
}

final class EventStreamCursorStore {
    static let keyPrefix = "hermes.native.event-stream.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load(environmentID: String, bridgeIdentityID: String?) -> EventStreamCursor? {
        let key = key(environmentID)
        guard let data = defaults.data(forKey: key) else { return nil }
        guard let cursor = try? JSONDecoder().decode(EventStreamCursor.self, from: data),
              cursor.seq >= 0,
              !cursor.streamId.isEmpty,
              !cursor.updatedAt.isEmpty,
              cursor.bridgeIdentityId == bridgeIdentityID else {
            defaults.removeObject(forKey: key)
            return nil
        }
        return cursor
    }

    func save(_ cursor: EventStreamCursor, environmentID: String) {
        guard cursor.seq >= 0, !cursor.streamId.isEmpty,
              let data = try? JSONEncoder().encode(cursor) else {
            clear(environmentID: environmentID)
            return
        }
        defaults.set(data, forKey: key(environmentID))
    }

    func clear(environmentID: String) {
        defaults.removeObject(forKey: key(environmentID))
    }

    private func key(_ environmentID: String) -> String {
        "\(Self.keyPrefix):\(environmentID)"
    }
}

struct EventStreamSnapshot: Equatable {
    var streamId: String
    var seq: Int64
    var oldestSeq: Int64
    var headSeq: Int64
    var buffer: Int
    var tasks: [HermesRequest]
    var agents: [HermesAgent]
}

struct SSEFrame: Equatable {
    var id: String?
    var event: String?
    var data: String
    var retryMilliseconds: Int?
}

/// Incremental UTF-8 SSE parser. It keeps incomplete bytes between calls,
/// ignores comments and unknown fields, and dispatches only at blank lines.
struct SSEParser {
    private var lineBytes: [UInt8] = []
    private var dataLines: [String] = []
    private var eventName: String?
    private var lastEventID: String?
    private var firstLine = true
    private(set) var retryIntervalMilliseconds: Int?
    /// Bridge keepalives arrive as SSE comments (": heartbeat 3974") and
    /// never become frames. They are counted so the stream's owner can
    /// treat a post-hello heartbeat as proof the stream is alive on a
    /// board where nothing is changing.
    private(set) var heartbeatCommentCount: Int = 0

    mutating func append(_ text: String) -> [SSEFrame] {
        append(Data(text.utf8))
    }

    mutating func append(_ bytes: Data) -> [SSEFrame] {
        var frames: [SSEFrame] = []
        for byte in bytes {
            if byte == 0x0A {
                var bytesForLine = lineBytes
                lineBytes.removeAll(keepingCapacity: true)
                if bytesForLine.last == 0x0D {
                    bytesForLine.removeLast()
                }
                let line = String(decoding: bytesForLine, as: UTF8.self)
                consume(line, frames: &frames)
            } else {
                lineBytes.append(byte)
            }
        }
        return frames
    }

    mutating func finish() -> [SSEFrame] {
        guard !lineBytes.isEmpty else { return [] }
        let line = String(decoding: lineBytes, as: UTF8.self)
        lineBytes.removeAll(keepingCapacity: true)
        var frames: [SSEFrame] = []
        consume(line, frames: &frames)
        return frames
    }

    private static func isHeartbeatComment(_ line: String) -> Bool {
        let content = line.dropFirst().trimmingCharacters(in: .whitespaces)
        return content == "heartbeat" || content.hasPrefix("heartbeat ")
    }

    private mutating func consume(_ rawLine: String, frames: inout [SSEFrame]) {
        var line = rawLine
        if firstLine {
            firstLine = false
            if line.hasPrefix("\u{FEFF}") {
                line.removeFirst()
            }
        }

        if line.isEmpty {
            if !dataLines.isEmpty {
                frames.append(SSEFrame(
                    id: lastEventID,
                    event: eventName,
                    data: dataLines.joined(separator: "\n"),
                    retryMilliseconds: retryIntervalMilliseconds))
            }
            dataLines.removeAll(keepingCapacity: true)
            eventName = nil
            return
        }
        guard !line.hasPrefix(":") else {
            if Self.isHeartbeatComment(line) {
                heartbeatCommentCount += 1
            }
            return
        }

        let field: String
        var value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[..<colon])
            value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") {
                value.removeFirst()
            }
        } else {
            field = line
            value = ""
        }

        switch field {
        case "data":
            dataLines.append(value)
        case "event":
            eventName = value
        case "id":
            if !value.contains("\0") {
                lastEventID = value
            }
        case "retry":
            if !value.isEmpty, value.allSatisfy({ $0.isNumber }), let retry = Int(value) {
                retryIntervalMilliseconds = retry
            }
        default:
            break
        }
    }
}

enum EventStreamPayload: Equatable {
    case json(String)
    case rawText(String)
}

struct EventStreamTaskObservation: Equatable {
    var id: String?
    var title: String?
    var status: String?
    var assignee: String?
    var tenant: String?
    var createdAt: String?
}

struct EventStreamRecord: Equatable {
    var seq: Int64
    var streamId: String
    var kind: String
    var taskId: String?
    var runId: String?
    var createdAt: Int64
    var payload: EventStreamPayload?
    var task: EventStreamTaskObservation?
}

struct EventStreamHello: Equatable {
    var streamId: String
    var oldestSeq: Int64
    var headSeq: Int64
    var buffer: Int
    var after: Int64
}

enum EventStreamMessage: Equatable {
    case hello(EventStreamHello)
    case event(EventStreamRecord)
    case heartbeat(EventStreamRecord)
    case snapshotRequired
    case ignored
}

enum EventStreamDecodeError: Error {
    case malformed
}

enum EventStreamFrameDecoder {
    static func decode(_ frame: SSEFrame) throws -> EventStreamMessage {
        let eventName = frame.event ?? "message"
        if eventName == "snapshot_required" {
            return .snapshotRequired
        }

        guard let data = frame.data.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let record = object as? [String: Any] else {
            if eventName == "hello" || eventName == "kanban" {
                throw EventStreamDecodeError.malformed
            }
            return .ignored
        }

        switch eventName {
        case "hello":
            guard let streamId = record["stream_id"] as? String,
                  !streamId.isEmpty,
                  let oldestSeq = integer(record["oldest_seq"]),
                  let headSeq = integer(record["head_seq"]),
                  let buffer = integer(record["buffer"]),
                  let after = integer(record["after"]),
                  oldestSeq >= 0, headSeq >= 0, buffer >= 0,
                  buffer <= Int64(Int.max), after >= 0 else {
                throw EventStreamDecodeError.malformed
            }
            return .hello(EventStreamHello(
                streamId: streamId,
                oldestSeq: oldestSeq,
                headSeq: headSeq,
                buffer: Int(buffer),
                after: after))

        case "kanban":
            guard let seq = integer(record["seq"]),
                  seq >= 0,
                  let streamId = record["stream_id"] as? String,
                  !streamId.isEmpty,
                  let kind = record["kind"] as? String,
                  !kind.isEmpty,
                  let createdAt = integer(record["created_at"]),
                  createdAt >= 0 else {
                throw EventStreamDecodeError.malformed
            }
            if let id = frame.id {
                guard let frameSequence = Int64(id), frameSequence == seq else {
                    throw EventStreamDecodeError.malformed
                }
            }
            let payload = decodePayload(record["payload"])
            let event = EventStreamRecord(
                seq: seq,
                streamId: streamId,
                kind: kind,
                taskId: displayValue(record["task_id"]),
                runId: displayValue(record["run_id"]),
                createdAt: createdAt,
                payload: payload,
                task: decodeTask(record["task"]))
            return kind == "heartbeat" ? .heartbeat(event) : .event(event)

        default:
            return .ignored
        }
    }

    private static func integer(_ value: Any?) -> Int64? {
        if let string = value as? String {
            return Int64(string)
        }
        guard let number = value as? NSNumber else { return nil }
        let type = String(cString: number.objCType)
        guard type != "c", type != "B" else { return nil }
        let double = number.doubleValue
        guard double.isFinite,
              double.rounded(.towardZero) == double,
              double >= 0,
              double < Double(Int64.max) else { return nil }
        return number.int64Value
    }

    private static func displayValue(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }

    private static func decodePayload(_ value: Any?) -> EventStreamPayload? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String {
            return .rawText(text)
        }
        guard JSONSerialization.isValidJSONObject(value) || value is NSNumber,
              let data = try? JSONSerialization.data(
                withJSONObject: value,
                options: [.sortedKeys, .fragmentsAllowed]),
              let text = String(data: data, encoding: .utf8) else {
            return .rawText(String(describing: value))
        }
        return .json(text)
    }

    private static func decodeTask(_ value: Any?) -> EventStreamTaskObservation? {
        guard let task = value as? [String: Any] else { return nil }
        return EventStreamTaskObservation(
            id: displayValue(task["id"]),
            title: task["title"] as? String,
            status: task["status"] as? String,
            assignee: task["assignee"] as? String,
            tenant: task["tenant"] as? String,
            createdAt: displayValue(task["created_at"]))
    }
}

enum EventStreamRoute {
    static let snapshot = "/api/spine/snapshot"
    static let stream = "/api/spine/stream"
}

enum EventStreamRequestBuilder {
    static func makeStreamRequest(
        baseURLString: String,
        token: String,
        cursor: EventStreamCursor?,
        authKind: BridgeAuthKind = .legacy
    ) throws -> URLRequest {
        let normalized = try normalizeBridgeURL(baseURLString)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            throw BridgeError.invalidRequest("A bridge token is required for live updates.")
        }
        guard var components = URLComponents(string: normalized) else {
            throw BridgeError.invalidURL("Bridge URL could not be parsed.")
        }
        components.path = components.path.hasSuffix("/")
            ? components.path + String(BridgeReadRoute.spineStream.dropFirst())
            : components.path + BridgeReadRoute.spineStream
        if let cursor {
            components.queryItems = [URLQueryItem(name: "stream_id", value: cursor.streamId)]
        }
        guard let url = components.url else {
            throw BridgeError.invalidURL("Bridge URL could not be parsed.")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue(cleanToken, forHTTPHeaderField: authKind.headerField)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 45
        if let cursor {
            request.setValue(String(cursor.seq), forHTTPHeaderField: "Last-Event-ID")
        }
        return request
    }
}

struct EventStreamTransportResponse {
    var statusCode: Int
    var contentType: String?
    var chunks: AsyncThrowingStream<Data, Error>
    var liveness: EventStreamLiveness
    var cancel: () -> Void
}

protocol EventStreamTransport {
    func open(_ request: URLRequest) async throws -> EventStreamTransportResponse
}

final class EventStreamLiveness: @unchecked Sendable {
    private let lock = NSLock()
    private var lastActivityAt = Date()
    private var hasExpired = false

    func recordActivity(at date: Date = Date()) {
        lock.lock()
        lastActivityAt = date
        lock.unlock()
    }

    func secondsSinceActivity(at date: Date = Date()) -> TimeInterval {
        lock.lock()
        let lastActivityAt = self.lastActivityAt
        lock.unlock()
        return date.timeIntervalSince(lastActivityAt)
    }

    func deadlineExceeded(
        _ deadline: TimeInterval,
        at date: Date = Date()
    ) -> Bool {
        lock.lock()
        let lastActivityAt = self.lastActivityAt
        lock.unlock()
        return EventStreamSupervisor.livenessDeadlineExceeded(
            lastActivityAt: lastActivityAt,
            now: date,
            deadline: deadline)
    }

    func markExpired() {
        lock.lock()
        hasExpired = true
        lock.unlock()
    }

    var expired: Bool {
        lock.lock()
        let value = hasExpired
        lock.unlock()
        return value
    }
}

private final class EventStreamProducerHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func install(_ task: Task<Void, Never>) {
        lock.lock()
        self.task = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}

final class URLSessionEventStreamTransport: EventStreamTransport {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 45
        session = URLSession(configuration: configuration)
    }

    func open(_ request: URLRequest) async throws -> EventStreamTransportResponse {
        // An approved device's stream never follows a redirect and
        // must be answered by exactly the address that was asked, so
        // its issued secret cannot be carried elsewhere. Original
        // connections are opened as before.
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        if RedirectGuard.refusesRedirects(for: request) {
            (bytes, response) = try await session.bytes(
                for: request, delegate: RedirectGuard.delegate)
            guard RedirectGuard.finalURLMatches(
                requested: request.url, final: response.url) else {
                throw BridgeError.malformed(
                    "The connection answered from a different address, so its answer was not used.")
            }
        } else {
            (bytes, response) = try await session.bytes(for: request)
        }
        guard let http = response as? HTTPURLResponse else {
            throw BridgeError.malformed("Live update response was not an HTTP response.")
        }
        let handle = EventStreamProducerHandle()
        let liveness = EventStreamLiveness()
        let chunks = AsyncThrowingStream<Data, Error> { continuation in
            let producer = Task {
                var chunk = Data()
                do {
                    for try await byte in bytes {
                        liveness.recordActivity()
                        chunk.append(byte)
                        if byte == 0x0A || chunk.count >= 256 {
                            continuation.yield(chunk)
                            chunk.removeAll(keepingCapacity: true)
                        }
                    }
                    if !chunk.isEmpty { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            handle.install(producer)
            continuation.onTermination = { _ in handle.cancel() }
        }
        return EventStreamTransportResponse(
            statusCode: http.statusCode,
            contentType: http.value(forHTTPHeaderField: "Content-Type"),
            chunks: chunks,
            liveness: liveness,
            cancel: { handle.cancel() })
    }
}
