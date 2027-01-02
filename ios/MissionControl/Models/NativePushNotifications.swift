import Foundation
import UserNotifications

enum NativePushNotificationKind: String, CaseIterable, Codable, Identifiable {
    case finished
    case stuck
    case needsApproval = "needs_approval"
    case failed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .finished: "Finished"
        case .stuck: "Stuck or waiting"
        case .needsApproval: "Needs your approval"
        case .failed: "Failed"
        }
    }
}

struct NativePushNotificationPreferences: Codable, Equatable {
    var finished = true
    var stuck = true
    var needsApproval = true
    var failed = true
    var timeSensitiveApproval = false

    func isEnabled(for kind: NativePushNotificationKind) -> Bool {
        switch kind {
        case .finished: finished
        case .stuck: stuck
        case .needsApproval: needsApproval
        case .failed: failed
        }
    }

    mutating func setEnabled(_ enabled: Bool, for kind: NativePushNotificationKind) {
        switch kind {
        case .finished: finished = enabled
        case .stuck: stuck = enabled
        case .needsApproval: needsApproval = enabled
        case .failed: failed = enabled
        }
    }

    enum CodingKeys: String, CodingKey {
        case finished
        case stuck
        case needsApproval = "needs_approval"
        case failed
        case timeSensitiveApproval = "time_sensitive_approval"
    }
}

struct NativePushConnectionSettings: Codable, Equatable {
    var enabled = false
    var preferences = NativePushNotificationPreferences()
    var showTaskNames = false
    var hasConfirmedRegistration = false
}

struct NativePushPreferenceStore {
    static let deviceEnabledKey = "hermes.native.push.device-enabled.v1"
    static let connectionPrefix = "hermes.native.push.connection.v1:"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var deviceEnabled: Bool {
        defaults.bool(forKey: Self.deviceEnabledKey)
    }

    func setDeviceEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.deviceEnabledKey)
    }

    func connectionSettings(environmentID: String) -> NativePushConnectionSettings {
        guard !environmentID.isEmpty,
              let data = defaults.data(forKey: Self.connectionKey(environmentID: environmentID)),
              let settings = try? JSONDecoder().decode(NativePushConnectionSettings.self, from: data) else {
            return NativePushConnectionSettings()
        }
        return settings
    }

    func saveConnectionSettings(_ settings: NativePushConnectionSettings, environmentID: String) {
        guard !environmentID.isEmpty,
              let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.connectionKey(environmentID: environmentID))
    }

    func removeConnectionSettings(environmentID: String) {
        guard !environmentID.isEmpty else { return }
        defaults.removeObject(forKey: Self.connectionKey(environmentID: environmentID))
    }

    static func connectionKey(environmentID: String) -> String {
        "\(connectionPrefix)\(environmentID)"
    }
}

enum NativePushPermissionState: Equatable {
    case notAsked
    case allowed
    case off
    case unavailable

    init(authorizationStatus: UNAuthorizationStatus) {
        switch authorizationStatus {
        case .notDetermined:
            self = .notAsked
        case .authorized, .provisional, .ephemeral:
            self = .allowed
        case .denied:
            self = .off
        @unknown default:
            self = .unavailable
        }
    }

    var label: String {
        switch self {
        case .notAsked: "Not asked"
        case .allowed: "Allowed"
        case .off: "Off"
        case .unavailable: "Status unavailable"
        }
    }
}

enum NativePushRegistrationState: Equatable {
    case demo
    case off
    case needsDevicePermission
    case needsConnection
    case settingUp
    case turningOff
    case registered
    /// This device is registered, but the computer has no Apple key yet.
    case waitingForSender
    case unsupported
    case failed
    case removalFailed

    var label: String {
        switch self {
        case .demo: "Demo never sends notifications."
        case .off: "Off"
        case .needsDevicePermission: "Allow notifications on this device first."
        case .needsConnection: "Connect to this agent connection to finish setup."
        case .settingUp: "Setting up notifications…"
        case .turningOff: "Turning off notifications…"
        case .registered: "Notifications are on for this connection."
        case .waitingForSender: "This device is ready. The computer isn’t set up to send notifications yet."
        case .unsupported: "This connection can’t send notifications yet."
        case .failed: "Couldn’t set up notifications for this connection."
        case .removalFailed: "Couldn’t turn off notifications for this connection."
        }
    }
}

enum NativePushPlatform: String, Codable {
    case ios
    case visionOS = "visionos"

    static var current: NativePushPlatform {
        #if os(visionOS)
        .visionOS
        #else
        .ios
        #endif
    }
}

struct NativePushRegistrationBody: Codable, Equatable {
    var deviceToken: String
    var platform: NativePushPlatform
    var topic: String
    var preferences: NativePushNotificationPreferences
    var showTaskNames: Bool

    enum CodingKeys: String, CodingKey {
        case deviceToken = "device_token"
        case platform
        case topic
        case preferences
        case showTaskNames = "show_task_names"
    }
}

struct NativePushUnregistrationBody: Codable, Equatable {
    var deviceToken: String
    var platform: NativePushPlatform
    var topic: String

    enum CodingKeys: String, CodingKey {
        case deviceToken = "device_token"
        case platform
        case topic
    }
}

struct NativePushRegistrationResponse: Decodable, Equatable {
    var registered: Bool
    /// Whether the bridge is set up to send. A bridge that doesn't say is
    /// older than sending itself.
    var sending: Bool?
}

struct NativePushPayload: Equatable {
    var agentID: String
    var kind: NativePushNotificationKind
    var taskID: String?
    var title: String
    var body: String

    static func parse(
        userInfo: [AnyHashable: Any],
        title: String,
        body: String
    ) -> NativePushPayload? {
        var values: [String: Any] = [:]
        for (key, value) in userInfo {
            guard let stringKey = key as? String else { continue }
            values[stringKey] = value
        }

        guard let agentID = nonEmptyString(values["agent_id"]),
              let kindValue = nonEmptyString(values["event_kind"]),
              let kind = NativePushNotificationKind(rawValue: kindValue) else {
            return nil
        }

        return NativePushPayload(
            agentID: agentID,
            kind: kind,
            taskID: nonEmptyString(values["task_id"]),
            title: title,
            body: body)
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct NativePushTapDestination: Identifiable {
    let id: UUID
    let taskID: String?
    let agentID: String?

    init(payload: NativePushPayload?) {
        id = UUID()
        taskID = payload?.taskID
        agentID = payload?.agentID
    }
}

enum NativeAgentPictureCatalog {
    static let directoryName = "AgentPictures"
    static let fallbackAssetName = "agent-fallback"
    /// The agents on the roster (`AgentRoster.profiles`). The notification
    /// extension can't see the roster, so the names are repeated here and a
    /// test keeps the two the same.
    static let knownAgentIDs: Set<String> = [
        "cap", "thor", "doctorstrange", "vision", "wanda", "panther",
        "antman", "spidey", "ironman", "hulk", "hawkeye", "fury", "widow",
        "captainmarvel", "xavier", "beast", "cyclops", "dazzler",
        "forge", "tutor",
        "watcher",
    ]

    static func assetName(forAgentID agentID: String) -> String {
        knownAgentIDs.contains(agentID) ? "agent-\(agentID)" : fallbackAssetName
    }

    static func pictureURL(forAgentID agentID: String, in bundle: Bundle) -> URL? {
        let exactAssetName = assetName(forAgentID: agentID)
        if let exact = bundle.url(
            forResource: exactAssetName,
            withExtension: "png",
            subdirectory: directoryName) {
            return exact
        }
        return bundle.url(
            forResource: fallbackAssetName,
            withExtension: "png",
            subdirectory: directoryName)
    }
}
