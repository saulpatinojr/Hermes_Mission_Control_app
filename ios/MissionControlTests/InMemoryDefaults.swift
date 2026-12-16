import Foundation

/// A `UserDefaults` that keeps every value in memory, for unit tests.
///
/// Tests used to create a throwaway `UserDefaults(suiteName:)` each. Those
/// are backed by the simulator's preferences service, a separate process, and
/// every first read, write and `removePersistentDomain` waits on it. On CI
/// that wait was seen to take from 40 seconds to four minutes on a freshly
/// booted simulator, pushing tests past their execution time allowance.
///
/// This type overrides every accessor the app's stores and the tests use, so
/// nothing reaches the preferences service and nothing is left on disk. It
/// follows the two `UserDefaults` rules the stores rely on: setting `nil`
/// removes the key, and a missing key reads as `nil`, `false` or zero.
final class InMemoryDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    /// A fresh, empty store. The initializer argument is unused because every
    /// accessor below is overridden; `nil` means no suite is created.
    static func isolated() -> InMemoryDefaults {
        InMemoryDefaults(suiteName: nil)!
    }

    private func read(_ key: String) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    private func write(_ value: Any?, _ key: String) {
        lock.lock()
        defer { lock.unlock() }
        if let value {
            values[key] = value
        } else {
            values.removeValue(forKey: key)
        }
    }

    // MARK: Reading

    override func object(forKey defaultName: String) -> Any? {
        read(defaultName)
    }

    override func string(forKey defaultName: String) -> String? {
        read(defaultName) as? String
    }

    override func array(forKey defaultName: String) -> [Any]? {
        read(defaultName) as? [Any]
    }

    override func dictionary(forKey defaultName: String) -> [String: Any]? {
        read(defaultName) as? [String: Any]
    }

    override func data(forKey defaultName: String) -> Data? {
        read(defaultName) as? Data
    }

    override func stringArray(forKey defaultName: String) -> [String]? {
        read(defaultName) as? [String]
    }

    override func integer(forKey defaultName: String) -> Int {
        (read(defaultName) as? NSNumber)?.intValue ?? 0
    }

    override func float(forKey defaultName: String) -> Float {
        (read(defaultName) as? NSNumber)?.floatValue ?? 0
    }

    override func double(forKey defaultName: String) -> Double {
        (read(defaultName) as? NSNumber)?.doubleValue ?? 0
    }

    override func bool(forKey defaultName: String) -> Bool {
        (read(defaultName) as? NSNumber)?.boolValue ?? false
    }

    override func dictionaryRepresentation() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    // MARK: Writing

    override func set(_ value: Any?, forKey defaultName: String) {
        write(value, defaultName)
    }

    override func set(_ value: Int, forKey defaultName: String) {
        write(NSNumber(value: value), defaultName)
    }

    override func set(_ value: Float, forKey defaultName: String) {
        write(NSNumber(value: value), defaultName)
    }

    override func set(_ value: Double, forKey defaultName: String) {
        write(NSNumber(value: value), defaultName)
    }

    override func set(_ value: Bool, forKey defaultName: String) {
        write(NSNumber(value: value), defaultName)
    }

    override func removeObject(forKey defaultName: String) {
        write(nil, defaultName)
    }

    /// Tests call this to clean up after themselves; here it empties the store.
    override func removePersistentDomain(forName domainName: String) {
        lock.lock()
        defer { lock.unlock() }
        values.removeAll()
    }
}
