import Foundation

enum AppAppearance: String, Codable, CaseIterable, Hashable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

struct AppearancePreferenceRecord: Codable, Equatable {
    var version: Int
    var appearance: AppAppearance
}

struct AppearancePreferenceStore {
    static let key = "hermes.appearance.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> AppAppearance {
        guard let data = defaults.data(forKey: Self.key),
              let record = try? JSONDecoder().decode(AppearancePreferenceRecord.self, from: data),
              record.version == 1 else {
            return .system
        }
        return record.appearance
    }

    func save(_ appearance: AppAppearance) {
        let record = AppearancePreferenceRecord(version: 1, appearance: appearance)
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
