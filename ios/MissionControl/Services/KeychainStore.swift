import Foundation
import Security

/// Minimal Keychain wrapper for bridge tokens. One generic-password
/// item per environment, account = environment id. Token values never
/// touch UserDefaults, files, or logs.
enum KeychainStore {
    static let service = "com.hybridcloudworks.missioncontrol.bridge-token"
    static let pairedDeviceCredentialService = "com.hybridcloudworks.missioncontrol.paired-device"
    static let pushDeviceTokenService = "com.hybridcloudworks.missioncontrol.push-device-token"

    static func token(for environmentId: String) -> String? {
        var query = baseQuery(environmentId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func setToken(_ token: String, for environmentId: String) -> Bool {
        guard let data = token.data(using: .utf8) else { return false }
        let query = baseQuery(environmentId)
        let attributes = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    static func removeToken(for environmentId: String) {
        SecItemDelete(baseQuery(environmentId) as CFDictionary)
    }

    static func pairedDeviceCredential(for environmentId: String) -> String? {
        read(service: pairedDeviceCredentialService, account: environmentId)
    }

    @discardableResult
    static func setPairedDeviceCredential(_ value: String, for environmentId: String) -> Bool {
        set(value, service: pairedDeviceCredentialService, account: environmentId)
    }

    static func removePairedDeviceCredential(for environmentId: String) {
        SecItemDelete(baseQuery(
            service: pairedDeviceCredentialService,
            account: environmentId) as CFDictionary)
    }

    static func pushDeviceToken(for topic: String) -> String? {
        read(service: pushDeviceTokenService, account: topic)
    }

    @discardableResult
    static func setPushDeviceToken(_ token: String, for topic: String) -> Bool {
        set(token, service: pushDeviceTokenService, account: topic)
    }

    static func removePushDeviceToken(for topic: String) {
        SecItemDelete(baseQuery(service: pushDeviceTokenService, account: topic) as CFDictionary)
    }

    private static func baseQuery(_ environmentId: String) -> [String: Any] {
        baseQuery(service: service, account: environmentId)
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func read(service: String, account: String) -> String? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func set(_ value: String, service: String, account: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query = baseQuery(service: service, account: account)
        let attributes = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }
}
