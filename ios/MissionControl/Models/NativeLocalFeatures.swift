import Foundation

enum NativeFocusTarget: Equatable, Hashable {
    case desk(String)
    case task(String)

    var storageKey: String {
        switch self {
        case .desk(let id):
            return "desk:\(id)"
        case .task(let id):
            return "task:\(id)"
        }
    }

    var id: String {
        switch self {
        case .desk(let id), .task(let id):
            return id
        }
    }
}

struct NativeFocusRecord: Codable, Equatable {
    var count: Int
    var lastFocusedAt: String
}

struct NativeLocalFeaturePreferences: Equatable {
    var frequentlyOpenedEnabled: Bool
    var soundsEnabled: Bool
}

enum NativeLocalFeatureScope {
    static func environmentID(for source: DataSource) -> String? {
        guard case .environment(let id) = source, !id.isEmpty else { return nil }
        return id
    }
}

enum NativeLocalFeatureCopy {
    static let forgetConfirmationTitle = "Turn off and forget?"
    static let forgetConfirmationMessage = "This turns off both features and deletes all locally recorded focus data for every environment on this device. You can't undo this. Nothing leaves this device."
}

struct NativeLocalFeatureStore {
    static let soundsEnabledKey = "hermes.native-features.sounds.v1"
    static let frequentlyOpenedPreferencePrefix = "hermes.native-features.frequently-opened.enabled.v1:"
    static let focusHistoryPrefix = "hermes.native-features.frequently-opened.history.v1:"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func preferences(environmentID: String?) -> NativeLocalFeaturePreferences {
        NativeLocalFeaturePreferences(
            frequentlyOpenedEnabled: environmentID.map {
                defaults.bool(forKey: Self.frequentlyOpenedPreferenceKey(environmentID: $0))
            } ?? false,
            soundsEnabled: defaults.bool(forKey: Self.soundsEnabledKey))
    }

    func setFrequentlyOpenedEnabled(_ enabled: Bool, environmentID: String) {
        guard !environmentID.isEmpty else { return }
        defaults.set(
            enabled,
            forKey: Self.frequentlyOpenedPreferenceKey(environmentID: environmentID))
    }

    func setSoundsEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.soundsEnabledKey)
    }

    func records(environmentID: String) -> [String: NativeFocusRecord] {
        guard !environmentID.isEmpty,
              let data = defaults.data(forKey: Self.focusHistoryKey(environmentID: environmentID)),
              let history = try? JSONDecoder().decode(NativeFocusHistory.self, from: data) else {
            return [:]
        }
        return history.records.filter { !$0.key.isEmpty && $0.value.count > 0 }
    }

    func recordFocus(
        _ target: NativeFocusTarget,
        environmentID: String,
        at timestamp: String
    ) {
        guard !environmentID.isEmpty,
              !target.id.isEmpty,
              preferences(environmentID: environmentID).frequentlyOpenedEnabled,
              !timestamp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let current = records(environmentID: environmentID)
        _ = recordFocus(
            target,
            environmentID: environmentID,
            at: timestamp,
            isEnabled: true,
            currentRecords: current)
    }

    func recordFocus(
        _ target: NativeFocusTarget,
        environmentID: String,
        at timestamp: String,
        isEnabled: Bool,
        currentRecords: [String: NativeFocusRecord]
    ) -> [String: NativeFocusRecord]? {
        guard isEnabled,
              !environmentID.isEmpty,
              !target.id.isEmpty,
              !timestamp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        var current = currentRecords
        let previousCount = max(0, current[target.storageKey]?.count ?? 0)
        current[target.storageKey] = NativeFocusRecord(
            count: previousCount < Int.max ? previousCount + 1 : previousCount,
            lastFocusedAt: timestamp)
        guard let data = try? JSONEncoder().encode(NativeFocusHistory(records: current)) else { return nil }
        defaults.set(data, forKey: Self.focusHistoryKey(environmentID: environmentID))
        return current
    }

    func removeEnvironmentData(environmentID: String) {
        guard !environmentID.isEmpty else { return }
        defaults.removeObject(forKey: Self.frequentlyOpenedPreferenceKey(environmentID: environmentID))
        defaults.removeObject(forKey: Self.focusHistoryKey(environmentID: environmentID))
    }

    func turnOffAndForget() {
        defaults.set(false, forKey: Self.soundsEnabledKey)
        let keys = Array(defaults.dictionaryRepresentation().keys)
        for key in keys {
            guard key.hasPrefix(Self.frequentlyOpenedPreferencePrefix)
                    || key.hasPrefix(Self.focusHistoryPrefix) else { continue }
            defaults.removeObject(forKey: key)
        }
    }

    static func frequentlyOpenedPreferenceKey(environmentID: String) -> String {
        "\(frequentlyOpenedPreferencePrefix)\(environmentID)"
    }

    static func focusHistoryKey(environmentID: String) -> String {
        "\(focusHistoryPrefix)\(environmentID)"
    }
}

private struct NativeFocusHistory: Codable {
    var records: [String: NativeFocusRecord]
}

enum NativeDeskWear {
    static func tintOpacity(focusCount: Int) -> Double {
        guard focusCount > 0 else { return 0 }
        return min(0.10, Double(min(focusCount, 5)) * 0.018)
    }
}

struct NativeUntouchedActivityItem: Equatable {
    var request: HermesRequest
    var lastEventAt: String
}

enum NativeUntouchedActivity {
    static func longest(
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        eventsLoaded: Bool
    ) -> NativeUntouchedActivityItem? {
        guard eventsLoaded else { return nil }
        let requestIDs = Set(requests.map(\.id))
        var eventTimes: [String: [(date: Date, value: String)]] = [:]
        var tasksWithUnusableTimes = Set<String>()

        for event in events where requestIDs.contains(event.taskId) {
            guard let date = HumanTimeFormatter.date(from: event.createdAt) else {
                tasksWithUnusableTimes.insert(event.taskId)
                continue
            }
            eventTimes[event.taskId, default: []].append((date, event.createdAt))
        }

        var seenTaskIDs = Set<String>()
        var candidates: [(item: NativeUntouchedActivityItem, date: Date)] = []
        for request in requests {
            guard seenTaskIDs.insert(request.id).inserted else { continue }
            guard !tasksWithUnusableTimes.contains(request.id),
                  let times = eventTimes[request.id],
                  let lastEvent = times.max(by: {
                      if $0.date != $1.date { return $0.date < $1.date }
                      return $0.value < $1.value
                  }) else { continue }
            candidates.append((
                NativeUntouchedActivityItem(request: request, lastEventAt: lastEvent.value),
                lastEvent.date))
        }

        return candidates.min { left, right in
            if left.date != right.date { return left.date < right.date }
            return left.item.request.id.localizedCaseInsensitiveCompare(right.item.request.id)
                == .orderedAscending
        }?.item
    }
}

enum NativeSoundCue: Equatable {
    case finished
    case stuck
    case needsApproval
}

enum NativeSoundEventMap {
    static func cue(for event: HermesBoardEvent) -> NativeSoundCue? {
        guard let notification = deriveNotifications(events: [event]).first else { return nil }
        switch notification.notificationClass {
        case .completed:
            return .finished
        case .blocked:
            return .stuck
        case .approvalRequired:
            return .needsApproval
        case .failed:
            return nil
        }
    }
}
