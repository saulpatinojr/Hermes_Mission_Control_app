import Foundation

/// How the connection's contract version compares with the one this app was
/// built for.
///
/// The connection's software reports `protocol_version`, one integer, in its
/// public health response (see `bridge/README.md`, "Protocol version"). The
/// number rises whenever a change would break an app written for the previous
/// value.
///
/// The check only informs. A connection that predates the version field still
/// works with this app, and a newer one may still work for most things, so
/// neither is cut off; the person is told which side to update.
struct BridgeProtocolStatus: Equatable {
    enum State: Equatable {
        /// The connection speaks the version this app was built for.
        case compatible
        /// The connection reported no version, or one lower than this app's.
        case connectionOlder
        /// The connection reported a higher version than this app was built for.
        case connectionNewer
    }

    /// The contract version this app was built for.
    static let supportedVersion = 1

    var state: State
    /// The version the connection reported, or nil when it reported none.
    var reported: Int?
    var supported: Int

    static func classify(reported: Int?, supported: Int = supportedVersion) -> BridgeProtocolStatus {
        guard let reported else {
            return BridgeProtocolStatus(state: .connectionOlder, reported: nil, supported: supported)
        }
        if reported == supported {
            return BridgeProtocolStatus(state: .compatible, reported: reported, supported: supported)
        }
        return BridgeProtocolStatus(
            state: reported > supported ? .connectionNewer : .connectionOlder,
            reported: reported,
            supported: supported)
    }

    /// The version in a decoded health response, or nil when it is missing or
    /// is not a whole number of at least 1. A JSON `true` is not a version,
    /// even though it bridges to the number 1.
    static func reportedVersion(in record: [String: Any]) -> Int? {
        guard let number = record["protocol_version"] as? NSNumber,
              CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else {
            return nil
        }
        let value = number.doubleValue
        guard value.isFinite, value == value.rounded(), value >= 1, value <= 1_000_000 else {
            return nil
        }
        return number.intValue
    }

    /// Plain-language advice, or nil when nothing needs doing.
    var notice: String? {
        switch state {
        case .compatible:
            return nil
        case .connectionOlder:
            return "This connection runs older software than this app expects. It should still work; update the connection’s software when you can."
        case .connectionNewer:
            return "This connection runs newer software than this app was built for. Update the app; some things may not work until you do."
        }
    }

    /// The reported version beside the one this app expects, for a details row.
    var versionLabel: String {
        let reportedText = reported.map(String.init) ?? "not reported"
        return "\(reportedText) (this app expects \(supported))"
    }
}
