import Foundation

/// One saved bridge environment, mirroring the web client's
/// `EnvironmentEntry` (deliverable 19 registry design). The bridge
/// token is deliberately NOT part of this record: tokens live in the
/// Keychain, keyed by environment id.
struct EnvironmentEntry: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var kind: String // always "bridge" in this version
    var bridgeUrl: String
    /// Capabilities this environment has itself earned, with the time
    /// they were recorded. Absent → the environment is in read posture.
    var verifiedCapabilities: VerifiedCapabilities?
    /// The bridge identity recorded for this environment (first sight
    /// from the health handshake). Compared against every later health
    /// response; a different id is a mismatch.
    var identity: BridgeIdentity?
    /// Non-secret metadata for a connection made by scanning or typing
    /// a one-time code from the computer. Absent → a connection added
    /// the original way, whose requests are unchanged. The secret the
    /// computer issued for this device lives only in the Keychain,
    /// keyed by environment id, exactly like an original token.
    var pairing: PairedDeviceMetadata? = nil

    /// How requests for this entry prove who they are. Derived from
    /// the presence of pairing metadata so a paired entry can never
    /// fall back to the original header.
    var authKind: BridgeAuthKind {
        pairing == nil ? .legacy : .paired
    }

    struct VerifiedCapabilities: Codable, Equatable {
        var flags: HermesCapabilities
        var verifiedAt: String
    }
}

/// Which header carries an entry's Keychain secret. Original
/// connections keep `X-Bridge-Token` byte for byte; a connection the
/// computer approved for this device sends `X-Device-Credential` and
/// never the original header.
enum BridgeAuthKind: String, Codable, Equatable {
    case legacy
    case paired

    var headerField: String {
        switch self {
        case .legacy: return "X-Bridge-Token"
        case .paired: return "X-Device-Credential"
        }
    }
}

/// What the computer approved when this device connected: viewing
/// only, or changes as well. Raw values are the bridge's own words.
enum PairedAccessLevel: String, Codable, Equatable {
    case read
    case controls
}

/// The only pairing facts stored beside the Keychain secret. No code,
/// no claim secret, and no issued secret ever appears here.
struct PairedDeviceMetadata: Codable, Equatable {
    var deviceId: String
    var label: String
    var scope: PairedAccessLevel
    var authKind: BridgeAuthKind
}

/// The versioned on-device registry, mirroring `hermes.environments.v1`.
struct EnvironmentRegistry: Codable, Equatable {
    var version: Int
    var activeId: String?
    var environments: [EnvironmentEntry]

    static var empty: EnvironmentRegistry {
        EnvironmentRegistry(version: 1, activeId: nil, environments: [])
    }

    func entry(id: String) -> EnvironmentEntry? {
        environments.first { $0.id == id }
    }

    var activeEntry: EnvironmentEntry? {
        guard let activeId else { return nil }
        return entry(id: activeId)
    }
}

/// The selected data source. Demo is a separate axis, never a registry
/// entry — mirroring the web client's source model.
enum DataSource: Equatable {
    case demo
    case environment(id: String)
}

/// Persists the registry and the source selection. Registry JSON is
/// stored under the same key the web client uses
/// (`hermes.environments.v1`); the record carries no secrets.
final class RegistryStore {
    static let registryKey = "hermes.environments.v1"
    static let dataSourceKey = "hermes.data-source.v1"
    static let boardCachePrefix = "hermes.desktop.board.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadRegistry() -> EnvironmentRegistry {
        guard let data = defaults.data(forKey: Self.registryKey),
              let registry = try? JSONDecoder().decode(EnvironmentRegistry.self, from: data),
              registry.version == 1 else {
            return .empty
        }
        return registry
    }

    func saveRegistry(_ registry: EnvironmentRegistry) {
        guard let data = try? JSONEncoder().encode(registry) else { return }
        defaults.set(data, forKey: Self.registryKey)
    }

    func loadDataSource() -> DataSource {
        guard let data = defaults.data(forKey: Self.dataSourceKey),
              let record = try? JSONDecoder().decode(SourceRecord.self, from: data) else {
            return .demo
        }
        switch record.kind {
        case "environment":
            if let id = record.id { return .environment(id: id) }
            return .demo
        default:
            return .demo
        }
    }

    func saveDataSource(_ source: DataSource) {
        let record: SourceRecord
        switch source {
        case .demo:
            record = SourceRecord(kind: "demo", id: nil)
        case .environment(let id):
            record = SourceRecord(kind: "environment", id: id)
        }
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.dataSourceKey)
    }

    private struct SourceRecord: Codable {
        var kind: String
        var id: String?
    }

    // MARK: - Per-environment board cache

    struct CachedBoard: Codable {
        var fetchedAt: String
        var requests: [HermesRequest]
    }

    func loadCachedBoard(environmentId: String) -> CachedBoard? {
        guard let data = defaults.data(forKey: "\(Self.boardCachePrefix):\(environmentId)"),
              let cached = try? JSONDecoder().decode(CachedBoard.self, from: data) else {
            return nil
        }
        return cached
    }

    func saveCachedBoard(environmentId: String, requests: [HermesRequest], fetchedAt: String) {
        let cached = CachedBoard(fetchedAt: fetchedAt, requests: requests)
        guard let data = try? JSONEncoder().encode(cached) else { return }
        defaults.set(data, forKey: "\(Self.boardCachePrefix):\(environmentId)")
    }

    func clearCachedBoard(environmentId: String) {
        defaults.removeObject(forKey: "\(Self.boardCachePrefix):\(environmentId)")
    }

    func loadCached<Value: Decodable>(
        _ type: Value.Type,
        bucket: String,
        scope: String,
        item: String? = nil
    ) -> Value? {
        guard let data = defaults.data(forKey: cacheKey(bucket: bucket, scope: scope, item: item)) else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: data)
    }

    func saveCached<Value: Encodable>(
        _ value: Value,
        bucket: String,
        scope: String,
        item: String? = nil
    ) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: cacheKey(bucket: bucket, scope: scope, item: item))
    }

    func removeCached(bucket: String, scope: String, item: String? = nil) {
        defaults.removeObject(forKey: cacheKey(bucket: bucket, scope: scope, item: item))
    }

    private func cacheKey(bucket: String, scope: String, item: String?) -> String {
        let suffix = item.map { ":\($0)" } ?? ""
        return "hermes.native.\(bucket).v1:\(scope)\(suffix)"
    }
}
