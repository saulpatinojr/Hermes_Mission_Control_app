import Foundation

enum BridgeError: Error, CustomStringConvertible {
    case invalidURL(String)
    case http(status: Int, detail: String?)
    case malformed(String)

    var description: String {
        switch self {
        case .invalidURL(let message):
            return message
        case .http(let status, let detail):
            if let detail, !detail.isEmpty { return "Bridge returned HTTP \(status): \(detail)" }
            return "Bridge returned HTTP \(status)."
        case .malformed(let message):
            return message
        }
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

/// The bridge read path: unauthenticated health (with the environment
/// identity handshake object) and the token-authenticated board fetch.
/// Read-only by construction in increment 1 — no write endpoints are
/// called anywhere in this client.
struct BridgeClient {
    let baseURLString: String

    init(bridgeUrl: String) throws {
        baseURLString = try normalizeBridgeURL(bridgeUrl)
    }

    private func endpoint(_ path: String) throws -> URL {
        guard let url = URL(string: baseURLString + path) else {
            throw BridgeError.invalidURL("Bridge URL could not be parsed.")
        }
        return url
    }

    private func fetchJSON(path: String, token: String?) async throws -> Any {
        var request = URLRequest(url: try endpoint(path))
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 20
        if let token, !token.trimmingCharacters(in: .whitespaces).isEmpty {
            request.setValue(token.trimmingCharacters(in: .whitespaces), forHTTPHeaderField: "X-Bridge-Token")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BridgeError.malformed("Bridge response was not an HTTP response.")
        }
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

        return BridgeHealth(ok: ok, statusText: statusText, taskCounts: counts,
                            identity: identity, checkedAt: Date())
    }

    /// `GET /api/board` — authenticated with the `X-Bridge-Token` header.
    func fetchBoard(token: String) async throws -> [HermesRequest] {
        let payload = try await fetchJSON(path: "/api/board", token: token)
        return try Self.collectTasks(payload).map(Self.mapTask)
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
