import Foundation

struct NativeAddon: Equatable, Identifiable {
    var id: String
    var tier: String?
    var installed: Bool?
    var label: String?
    var name: String?
    var kind: String?
    var version: String?
    var description: String?

    var displayName: String? {
        label ?? name
    }
}

struct NativeAddonsSnapshot: Equatable {
    var addons: [NativeAddon]?
    var sourceStatus: String?
    var unverifiedPresentCount: Int?

    var sourceIsUnknown: Bool {
        guard addons != nil, let sourceStatus else { return true }
        return sourceStatus.caseInsensitiveCompare("unknown") == .orderedSame
    }

    var officialInstalledAddons: [NativeAddon] {
        guard !sourceIsUnknown else { return [] }
        return (addons ?? []).filter { $0.tier == "official" && $0.installed == true }
    }

    static func map(_ payload: Any) throws -> NativeAddonsSnapshot {
        guard let root = NativeReadJSON.object(payload),
              NativeReadJSON.bool(root["ok"]) == true else {
            throw NativeAddonsDecodeError.invalidResponse
        }

        let addons: [NativeAddon]?
        if let rawAddons = root["addons"],
           !(rawAddons is NSNull),
           let values = NativeReadJSON.array(rawAddons) {
            addons = values.compactMap { value in
                guard let item = NativeReadJSON.object(value),
                      let id = NativeReadJSON.string(item["id"]) else { return nil }
                return NativeAddon(
                    id: id,
                    tier: NativeReadJSON.string(item["tier"]),
                    installed: NativeReadJSON.bool(item["installed"]),
                    label: NativeReadJSON.string(item["label"]),
                    name: NativeReadJSON.string(item["name"]),
                    kind: NativeReadJSON.string(item["kind"]),
                    version: NativeReadJSON.string(item["version"]),
                    description: NativeReadJSON.string(item["description"]))
            }
        } else {
            addons = nil
        }

        return NativeAddonsSnapshot(
            addons: addons,
            sourceStatus: NativeReadJSON.string(root["source_status"]),
            unverifiedPresentCount: NativeReadJSON.count(root["unverified_present_count"]))
    }
}

enum NativeAddonsDecodeError: Error {
    case invalidResponse
}

enum NativeAddonsLoadState: Equatable {
    case idle
    case loading
    case loaded
    case unavailable
    case unsupported
    case unauthorized
    case failed
}

enum NativeAddonsFailure: Equatable {
    case unsupported
    case unauthorized
    case transient

    static func classify(statusCode: Int) -> NativeAddonsFailure {
        if statusCode == 404 { return .unsupported }
        if statusCode == 401 || statusCode == 403 { return .unauthorized }
        return .transient
    }
}
