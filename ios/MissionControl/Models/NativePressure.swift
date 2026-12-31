import Foundation

enum NativePressureDecodeError: Error {
    case invalidResponse
}

enum NativePressureValue: Equatable {
    case seconds(Double)
    case unknown
}

struct NativePressureBasis: Equatable {
    var source: String?
    var timeInState: Bool?
    var respawns: Bool?
    var absent: Bool?
    var absentReason: String?
    var score: Double?
}

struct NativePressureActiveRun: Equatable {
    var runID: String?
    var profile: String?
    var startedAt: String?
    var lastHeartbeatAt: String?
    var heartbeatAgeSeconds: Double?
}

struct NativePressureTask: Equatable {
    var taskID: String?
    var status: String?
    var assignee: String?
    var tenant: String?
    var createdAt: String?
    var timeInStateSeconds: [String: NativePressureValue]?
    var currentStateSince: String?
    var currentStateSeconds: Double?
    var reconstructedStatus: String?
    var reconstructionMatches: Bool?
    var eventCounts: [String: Int]?
    var runs: Int?
    var runOutcomes: [String: Int]?
    var respawns: Int?
    var consecutiveFailures: Int?
    var blockRecurrences: Int?
    var lastHeartbeatAt: String?
    var activeRun: NativePressureActiveRun?
}

struct NativePressureAgent: Equatable {
    var profile: String?
    var runs: Int?
    var runOutcomes: [String: Int]?
    var eventCounts: [String: Int]?
    var activeRuns: Int?
    var assignedOpenTasks: Int?
}

struct NativePressureSnapshot: Equatable {
    var derived: Bool?
    var asOf: String?
    var basis: NativePressureBasis?
    var tasks: [NativePressureTask]?
    var agents: [NativePressureAgent]?

    static func decode(_ data: Data) throws -> NativePressureSnapshot {
        guard let raw = try? JSONSerialization.jsonObject(with: data) else {
            throw NativePressureDecodeError.invalidResponse
        }
        return try map(raw)
    }

    static func map(_ payload: Any) throws -> NativePressureSnapshot {
        guard let root = NativeReadJSON.object(payload),
              NativeReadJSON.bool(root["ok"]) == true else {
            throw NativePressureDecodeError.invalidResponse
        }
        return NativePressureSnapshot(
            derived: NativeReadJSON.bool(root["derived"]),
            asOf: NativeReadJSON.string(root["as_of"]),
            basis: NativeReadJSON.object(root["basis"]).map(NativePressureBasis.init),
            tasks: NativeReadJSON.array(root["tasks"])?.compactMap {
                NativeReadJSON.object($0).map(NativePressureTask.init)
            },
            agents: NativeReadJSON.array(root["agents"])?.compactMap {
                NativeReadJSON.object($0).map(NativePressureAgent.init)
            })
    }
}

enum NativePressureReadFailure: Equatable {
    case unsupported
    case unauthorized
    case transient

    static func classify(statusCode: Int) -> NativePressureReadFailure {
        if statusCode == 404 { return .unsupported }
        if statusCode == 401 || statusCode == 403 { return .unauthorized }
        return .transient
    }
}

enum NativePressureLoadState: Equatable {
    case idle
    case loading
    case loaded
    case unsupported
    case unauthorized
    case failed
}

enum NativeDurationFormatter {
    /// "28 min" or "1 h 10 min", for the narrow column of a screen.
    static func short(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "unknown" }
        let minutes = Int(min(seconds, 100_000_000_000)) / 60
        if minutes < 1 { return "under 1 min" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 {
            return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min"
        }
        return hours / 24 == 1 ? "1 day" : "\(hours / 24) days"
    }

    static func label(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "unknown" }
        let wholeSeconds = Int(min(seconds.rounded(.down), 100_000_000_000))
        if wholeSeconds < 60 {
            return "\(wholeSeconds) \(wholeSeconds == 1 ? "second" : "seconds")"
        }
        let minutes = wholeSeconds / 60
        if minutes < 60 {
            return "\(minutes) \(minutes == 1 ? "minute" : "minutes")"
        }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if hours < 24 {
            if remainingMinutes == 0 {
                return "\(hours) \(hours == 1 ? "hour" : "hours")"
            }
            return "\(hours) \(hours == 1 ? "hour" : "hours") and \(remainingMinutes) \(remainingMinutes == 1 ? "minute" : "minutes")"
        }
        let days = hours / 24
        return "\(days) \(days == 1 ? "day" : "days")"
    }
}

private extension NativePressureBasis {
    init(_ value: [String: Any]) {
        source = NativeReadJSON.string(value["source"])
        timeInState = NativeReadJSON.bool(value["time_in_state"])
        respawns = NativeReadJSON.bool(value["respawns"])
        absent = NativeReadJSON.bool(value["absent"])
        absentReason = NativeReadJSON.string(value["absent_reason"])
        score = NativeReadJSON.nonNegativeNumber(value["score"])
    }
}

private extension NativePressureTask {
    init(_ value: [String: Any]) {
        taskID = NativeReadJSON.string(value["task_id"])
        status = NativeReadJSON.string(value["status"])
        assignee = NativeReadJSON.string(value["assignee"])
        tenant = NativeReadJSON.string(value["tenant"])
        createdAt = NativeReadJSON.timestamp(value["created_at"])
        timeInStateSeconds = NativeReadJSON.metricMap(value["time_in_state_seconds"])
        currentStateSince = NativeReadJSON.timestamp(value["current_state_since"])
        currentStateSeconds = NativeReadJSON.nonNegativeNumber(value["current_state_seconds"])
        reconstructedStatus = NativeReadJSON.string(value["reconstructed_status"])
        reconstructionMatches = NativeReadJSON.bool(value["reconstruction_matches"])
        eventCounts = NativeReadJSON.integerMap(value["event_counts"])
        runs = NativeReadJSON.count(value["runs"])
        runOutcomes = NativeReadJSON.integerMap(value["run_outcomes"])
        respawns = NativeReadJSON.count(value["respawns"])
        consecutiveFailures = NativeReadJSON.count(value["consecutive_failures"])
        blockRecurrences = NativeReadJSON.count(value["block_recurrences"])
        lastHeartbeatAt = NativeReadJSON.timestamp(value["last_heartbeat_at"])
        activeRun = NativeReadJSON.object(value["active_run"]).map(NativePressureActiveRun.init)
    }
}

private extension NativePressureActiveRun {
    init(_ value: [String: Any]) {
        runID = NativeReadJSON.text(value["run_id"])
        profile = NativeReadJSON.string(value["profile"])
        startedAt = NativeReadJSON.timestamp(value["started_at"])
        lastHeartbeatAt = NativeReadJSON.timestamp(value["last_heartbeat_at"])
        heartbeatAgeSeconds = NativeReadJSON.nonNegativeNumber(value["heartbeat_age_seconds"])
    }
}

private extension NativePressureAgent {
    init(_ value: [String: Any]) {
        profile = NativeReadJSON.string(value["profile"])
        runs = NativeReadJSON.count(value["runs"])
        runOutcomes = NativeReadJSON.integerMap(value["run_outcomes"])
        eventCounts = NativeReadJSON.integerMap(value["event_counts"])
        activeRuns = NativeReadJSON.count(value["active_runs"])
        assignedOpenTasks = NativeReadJSON.count(value["assigned_open_tasks"])
    }
}

enum NativeReadJSON {
    static func object(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    static func string(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func text(_ value: Any?) -> String? {
        if let string = string(value) { return string }
        guard let number = value as? NSNumber,
              !isBoolean(number) else { return nil }
        return number.stringValue
    }

    static func timestamp(_ value: Any?) -> String? {
        if let string = string(value) { return string }
        guard let numericValue = number(value) else { return nil }
        return String(numericValue)
    }

    static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, isBoolean(number) else { return nil }
        return number.boolValue
    }

    static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              !isBoolean(number) else { return nil }
        let result = number.doubleValue
        return result.isFinite ? result : nil
    }

    static func integer(_ value: Any?) -> Int? {
        guard let value = number(value),
              value.rounded(.towardZero) == value,
              value >= Double(Int.min),
              value < -Double(Int.min) else { return nil }
        return Int(value)
    }

    static func count(_ value: Any?) -> Int? {
        guard let value = integer(value), value >= 0 else { return nil }
        return value
    }

    static func nonNegativeNumber(_ value: Any?) -> Double? {
        guard let value = number(value), value >= 0 else { return nil }
        return value
    }

    static func integerMap(_ value: Any?) -> [String: Int]? {
        guard let values = object(value) else { return nil }
        var result: [String: Int] = [:]
        for (key, rawValue) in values {
            if let number = count(rawValue) {
                result[key] = number
            }
        }
        return result
    }

    static func metricMap(_ value: Any?) -> [String: NativePressureValue]? {
        guard let values = object(value) else { return nil }
        var result: [String: NativePressureValue] = [:]
        for (key, rawValue) in values {
            if let seconds = number(rawValue), seconds >= 0 {
                result[key] = .seconds(seconds)
            } else {
                result[key] = .unknown
            }
        }
        return result
    }

    private static func isBoolean(_ value: NSNumber) -> Bool {
        String(cString: value.objCType) == "c"
    }
}
