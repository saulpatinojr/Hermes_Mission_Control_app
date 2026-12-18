import CoreFoundation
import Foundation

struct PairingLabels: Equatable {
    var environmentID: String?
    var environmentName: String?
    var environmentRole: String?
}

struct PairingPayload: Equatable {
    let baseURL: String
    let pairingID: String
    let code: String
    let expiresAt: Int64
    let labels: PairingLabels

    var displayName: String {
        labels.environmentName ?? "This computer"
    }
}

enum PairingFlowError: Error, LocalizedError, Equatable {
    case foreign
    case unsupportedVersion
    case malformed
    case oversized
    case expired
    case timedOut
    case disallowedAddress
    case duplicate
    case invalidDeviceLabel
    case identityMismatchBeforeClaim
    case identityMismatchAfterCollect
    case claimRefused
    case responseInvalid
    case requestFailed

    var errorDescription: String? {
        switch self {
        case .foreign:
            "This isn’t a Mission Control pairing code."
        case .unsupportedVersion:
            "This pairing code version isn’t supported."
        case .malformed:
            "This pairing code can’t be read."
        case .oversized:
            "This pairing code is too long."
        case .expired:
            "This pairing request has expired. Start again with a new code."
        case .timedOut:
            "Approval took too long. Start again with a new code."
        case .disallowedAddress:
            "This address can’t be used for pairing."
        case .duplicate:
            "A connection for this computer already exists. Remove it first."
        case .invalidDeviceLabel:
            "Enter a plain device name of up to 64 characters."
        case .identityMismatchBeforeClaim:
            "The computer doesn’t match this request. No connection was made."
        case .identityMismatchAfterCollect:
            "The computer changed during pairing. The connection wasn’t saved."
        case .claimRefused:
            "The computer couldn’t start this connection. Start again with a new code."
        case .responseInvalid:
            "The computer returned an unexpected response. Start again."
        case .requestFailed:
            "We couldn’t complete the connection. Start again."
        }
    }
}

enum PairingPayloadParser {
    static let prefix = "mc-pair:v1:"
    static let maxPayloadCharacters = 2_048

    private static let requiredFields: Set<String> = [
        "base_url", "pairing_id", "code", "expires_at", "labels",
    ]
    private static let allowedFields = requiredFields
    private static let allowedLabelFields: Set<String> = [
        "environment_id", "environment_name", "environment_role",
    ]

    static func parse(_ text: String, now: Date = Date()) throws -> PairingPayload {
        guard text.utf8.count <= maxPayloadCharacters else {
            throw PairingFlowError.oversized
        }
        guard text.hasPrefix(prefix) else {
            if text.hasPrefix("mc-pair:") {
                throw PairingFlowError.unsupportedVersion
            }
            throw PairingFlowError.foreign
        }

        let encoded = String(text.dropFirst(prefix.count))
        guard !encoded.isEmpty,
              encoded.utf8.allSatisfy(isBase64URLByte),
              encoded.utf8.count % 4 != 1 else {
            throw PairingFlowError.malformed
        }
        let standard = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padded = standard + String(repeating: "=", count: (4 - standard.count % 4) % 4)
        guard let json = Data(base64Encoded: padded) else {
            throw PairingFlowError.malformed
        }

        do {
            var scanner = JSONDuplicateKeyScanner(data: json)
            try scanner.scan()
        } catch {
            throw PairingFlowError.malformed
        }

        guard let object = try? JSONSerialization.jsonObject(with: json),
              let fields = object as? [String: Any] else {
            throw PairingFlowError.malformed
        }
        let keys = Set(fields.keys)
        guard requiredFields.isSubset(of: keys) else {
            throw PairingFlowError.malformed
        }
        guard keys.isSubset(of: allowedFields) else {
            throw PairingFlowError.malformed
        }
        guard let baseURL = fields["base_url"] as? String,
              let pairingID = fields["pairing_id"] as? String,
              let code = fields["code"] as? String,
              isValidPairingID(pairingID),
              isValidSecretText(code) else {
            throw PairingFlowError.malformed
        }
        guard isAllowedAddress(baseURL) else {
            throw PairingFlowError.disallowedAddress
        }

        guard let expiryNumber = fields["expires_at"] as? NSNumber,
              isIntegerNumber(expiryNumber),
              let expiry = Int64(expiryNumber.stringValue) else {
            throw PairingFlowError.malformed
        }
        guard expiry > 0, expiry <= 9_007_199_254_740_991 else {
            throw PairingFlowError.malformed
        }
        guard TimeInterval(expiry) > now.timeIntervalSince1970 else {
            throw PairingFlowError.expired
        }

        guard let rawLabels = fields["labels"] as? [String: Any],
              Set(rawLabels.keys).isSubset(of: allowedLabelFields) else {
            throw PairingFlowError.malformed
        }
        let labels = try parseLabels(rawLabels)
        return PairingPayload(
            baseURL: baseURL,
            pairingID: pairingID,
            code: code,
            expiresAt: expiry,
            labels: labels)
    }

    static func validateDeviceLabel(_ label: String) -> String? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.count <= 64,
              isPlainText(trimmed) else {
            return nil
        }
        return trimmed
    }

    static func boundedDeviceLabel(_ label: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in label.unicodeScalars.prefix(64) {
            scalars.append(scalar)
        }
        return String(scalars)
    }

    private static func parseLabels(_ raw: [String: Any]) throws -> PairingLabels {
        func value(_ key: String) throws -> String? {
            guard let item = raw[key] else { return nil }
            guard let text = item as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.unicodeScalars.count <= 64,
                  isPlainText(text) else {
                throw PairingFlowError.malformed
            }
            return text
        }
        return try PairingLabels(
            environmentID: value("environment_id"),
            environmentName: value("environment_name"),
            environmentRole: value("environment_role"))
    }

    private static func isBase64URLByte(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
            || (48...57).contains(byte) || byte == 45 || byte == 95
    }

    private static func isIntegerNumber(_ number: NSNumber) -> Bool {
        guard CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else { return false }
        let type = String(cString: number.objCType)
        return ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"]
            .contains(type)
    }

    private static func isValidPairingID(_ value: String) -> Bool {
        value.utf8.count == 32
            && value.utf8.allSatisfy {
                (48...57).contains($0) || (97...102).contains($0)
            }
    }

    private static func isValidSecretText(_ value: String) -> Bool {
        (22...128).contains(value.utf8.count)
            && value.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0)
                    || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
    }

    private static func isPlainText(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned,
                 .lineSeparator, .paragraphSeparator:
                return false
            default:
                return true
            }
        }
    }

    private static func isAllowedAddress(_ value: String) -> Bool {
        guard value.utf8.count <= 512,
              value.utf8.allSatisfy({ (33...126).contains($0) }),
              value.hasPrefix("https://"),
              !value.contains("\\"),
              !value.contains("?"),
              !value.contains("#") else {
            return false
        }
        let remainder = String(value.dropFirst("https://".count))
        let authority: String
        let path: String?
        if let slash = remainder.firstIndex(of: "/") {
            authority = String(remainder[..<slash])
            path = String(remainder[slash...])
        } else {
            authority = remainder
            path = nil
        }
        guard !authority.isEmpty, !authority.contains("@"),
              let parsed = splitAuthority(authority),
              isValidPort(parsed.port) else {
            return false
        }
        if parsed.isIPv6 {
            guard isValidIPv6(parsed.host) else { return false }
        } else if parsed.host.unicodeScalars.allSatisfy({
            (48...57).contains($0.value) || $0 == "."
        }) {
            guard isValidIPv4(parsed.host) else { return false }
        } else {
            guard isValidDNSName(parsed.host) else { return false }
        }
        return path.map(isValidPath) ?? true
    }

    private static func splitAuthority(
        _ authority: String
    ) -> (host: String, port: String?, isIPv6: Bool)? {
        if authority.hasPrefix("[") {
            guard let closing = authority.firstIndex(of: "]") else { return nil }
            let host = String(authority[authority.index(after: authority.startIndex)..<closing])
            let tail = String(authority[authority.index(after: closing)...])
            if tail.isEmpty { return (host, nil, true) }
            guard tail.hasPrefix(":") else { return nil }
            return (host, String(tail.dropFirst()), true)
        }
        let pieces = authority.split(separator: ":", omittingEmptySubsequences: false)
        guard pieces.count <= 2, !pieces[0].isEmpty else { return nil }
        let port = pieces.count == 2 ? String(pieces[1]) : nil
        return (String(pieces[0]), port, false)
    }

    private static func isValidPort(_ port: String?) -> Bool {
        guard let port else { return true }
        guard !port.isEmpty, port.utf8.count <= 5,
              port.first != "0",
              port.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(port) else {
            return false
        }
        return (1...65_535).contains(number)
    }

    private static func isValidDNSName(_ host: String) -> Bool {
        guard host.utf8.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        for label in labels {
            guard (1...63).contains(label.utf8.count),
                  let first = label.first, let last = label.last,
                  isASCIIAlphaNumeric(first), isASCIIAlphaNumeric(last),
                  label.allSatisfy({ isASCIIAlphaNumeric($0) || $0 == "-" }) else {
                return false
            }
        }
        guard let final = labels.last.map(String.init) else { return false }
        let finalIsNumeric = final.utf8.allSatisfy { (48...57).contains($0) }
        let finalIsHexAddress = final.lowercased().hasPrefix("0x")
            && final.utf8.dropFirst(2).allSatisfy {
                (48...57).contains($0) || (65...70).contains($0)
                    || (97...102).contains($0)
            }
        return !finalIsNumeric && !finalIsHexAddress
    }

    private static func isASCIIAlphaNumeric(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1 else {
            return false
        }
        return (48...57).contains(scalar.value)
            || (65...90).contains(scalar.value)
            || (97...122).contains(scalar.value)
    }

    private static func isValidIPv4(_ value: String) -> Bool {
        let groups = value.split(separator: ".", omittingEmptySubsequences: false)
        guard groups.count == 4 else { return false }
        return groups.allSatisfy { group in
            guard !group.isEmpty, group.utf8.allSatisfy({ (48...57).contains($0) }),
                  group.count == 1 || group.first != "0",
                  let octet = Int(group) else {
                return false
            }
            return (0...255).contains(octet)
        }
    }

    private static func isValidIPv6(_ value: String) -> Bool {
        guard !value.isEmpty,
              !value.contains(":::"),
              value.unicodeScalars.allSatisfy({
                  (48...57).contains($0.value) || (65...70).contains($0.value)
                      || (97...102).contains($0.value)
                      || $0 == ":" || $0 == "."
              }) else {
            return false
        }
        let pieces = value.components(separatedBy: "::")
        guard pieces.count <= 2 else { return false }
        let compressed = pieces.count == 2
        if !compressed && (value.hasPrefix(":") || value.hasSuffix(":")) {
            return false
        }
        let left = pieces[0].split(separator: ":", omittingEmptySubsequences: true).map(String.init)
        let right = compressed
            ? pieces[1].split(separator: ":", omittingEmptySubsequences: true).map(String.init)
            : []
        var groups = left + right
        if let last = groups.last, last.contains(".") {
            guard isValidIPv4(last) else { return false }
            groups[groups.count - 1] = "0"
            groups.append("0")
        } else if groups.contains(where: { $0.contains(".") }) {
            return false
        }
        guard groups.allSatisfy({
            (1...4).contains($0.utf8.count)
                && $0.utf8.allSatisfy {
                    (48...57).contains($0) || (65...70).contains($0)
                        || (97...102).contains($0)
                }
        }) else {
            return false
        }
        return compressed ? groups.count < 8 : groups.count == 8
    }

    private static func isValidPath(_ path: String) -> Bool {
        guard path == "/" || path.hasPrefix("/") else { return false }
        if path == "/" { return true }
        let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        for (index, segmentSlice) in segments.enumerated() {
            let segment = String(segmentSlice)
            if segment.isEmpty {
                if index == segments.count - 1 { continue }
                return false
            }
            let bytes = Array(segment.utf8)
            var decoded: [UInt8] = []
            var cursor = 0
            while cursor < bytes.count {
                let byte = bytes[cursor]
                if byte == 37 {
                    guard cursor + 2 < bytes.count,
                          let high = hexValue(bytes[cursor + 1]),
                          let low = hexValue(bytes[cursor + 2]) else {
                        return false
                    }
                    let escaped = high * 16 + low
                    guard escaped >= 32, escaped < 127,
                          escaped != 47, escaped != 92 else {
                        return false
                    }
                    decoded.append(escaped)
                    cursor += 3
                    continue
                }
                guard isPathByte(byte) else { return false }
                decoded.append(byte)
                cursor += 1
            }
            if decoded == [46] || decoded == [46, 46] { return false }
        }
        return true
    }

    private static func isPathByte(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
            || (48...57).contains(byte)
            || [45, 46, 95, 126, 33, 36, 38, 39, 40, 41, 42, 43, 44, 59, 61, 58, 64]
                .contains(byte)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
    }
}

/// A small structural JSON reader used only to reject duplicate object
/// keys before Foundation decodes the payload into dictionaries.
private struct JSONDuplicateKeyScanner {
    private let bytes: [UInt8]
    private var index = 0

    init(data: Data) {
        bytes = Array(data)
    }

    mutating func scan() throws {
        try parseValue(depth: 0)
        skipWhitespace()
        guard index == bytes.count else { throw PairingFlowError.malformed }
    }

    private mutating func parseValue(depth: Int) throws {
        guard depth <= 24 else { throw PairingFlowError.malformed }
        skipWhitespace()
        guard index < bytes.count else { throw PairingFlowError.malformed }
        switch bytes[index] {
        case 34:
            _ = try parseString()
        case 123:
            try parseObject(depth: depth + 1)
        case 91:
            try parseArray(depth: depth + 1)
        case 116:
            try parseLiteral(Array("true".utf8))
        case 102:
            try parseLiteral(Array("false".utf8))
        case 110:
            try parseLiteral(Array("null".utf8))
        default:
            try parseNumber()
        }
    }

    private mutating func parseObject(depth: Int) throws {
        index += 1
        skipWhitespace()
        if consume(125) { return }
        var keys = Set<Data>()
        while true {
            skipWhitespace()
            let key = try parseString()
            let keyData = Data(key.utf8)
            guard keys.insert(keyData).inserted else {
                throw PairingFlowError.malformed
            }
            skipWhitespace()
            guard consume(58) else { throw PairingFlowError.malformed }
            try parseValue(depth: depth)
            skipWhitespace()
            if consume(125) { return }
            guard consume(44) else { throw PairingFlowError.malformed }
        }
    }

    private mutating func parseArray(depth: Int) throws {
        index += 1
        skipWhitespace()
        if consume(93) { return }
        while true {
            try parseValue(depth: depth)
            skipWhitespace()
            if consume(93) { return }
            guard consume(44) else { throw PairingFlowError.malformed }
        }
    }

    private mutating func parseString() throws -> String {
        guard index < bytes.count, bytes[index] == 34 else {
            throw PairingFlowError.malformed
        }
        let start = index
        index += 1
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 34 {
                index += 1
                let encoded = Data(bytes[start..<index])
                guard let value = try? JSONDecoder().decode(String.self, from: encoded) else {
                    throw PairingFlowError.malformed
                }
                return value
            }
            if byte == 92 {
                index += 1
                guard index < bytes.count else { throw PairingFlowError.malformed }
                index += 1
            } else {
                guard byte >= 32 else { throw PairingFlowError.malformed }
                index += 1
            }
        }
        throw PairingFlowError.malformed
    }

    private mutating func parseLiteral(_ literal: [UInt8]) throws {
        guard index + literal.count <= bytes.count,
              Array(bytes[index..<(index + literal.count)]) == literal else {
            throw PairingFlowError.malformed
        }
        index += literal.count
    }

    private mutating func parseNumber() throws {
        let start = index
        if consume(45), index >= bytes.count { throw PairingFlowError.malformed }
        if consume(48) {
            // JSONSerialization below rejects a leading zero with more digits.
        } else {
            guard consumeDigit(minimum: 49, maximum: 57) else {
                throw PairingFlowError.malformed
            }
            while consumeDigit(minimum: 48, maximum: 57) {}
        }
        if consume(46) {
            guard consumeDigit(minimum: 48, maximum: 57) else {
                throw PairingFlowError.malformed
            }
            while consumeDigit(minimum: 48, maximum: 57) {}
        }
        if consume(101) || consume(69) {
            if !consume(43) { _ = consume(45) }
            guard consumeDigit(minimum: 48, maximum: 57) else {
                throw PairingFlowError.malformed
            }
            while consumeDigit(minimum: 48, maximum: 57) {}
        }
        guard index > start else { throw PairingFlowError.malformed }
    }

    private mutating func consumeDigit(minimum: UInt8, maximum: UInt8) -> Bool {
        guard index < bytes.count, (minimum...maximum).contains(bytes[index]) else {
            return false
        }
        index += 1
        return true
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        guard index < bytes.count, bytes[index] == byte else { return false }
        index += 1
        return true
    }

    private mutating func skipWhitespace() {
        while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) {
            index += 1
        }
    }
}

struct PairingHealthResult {
    var ok: Bool
    var identity: BridgeIdentity?
}

struct PairingHTTPResponse {
    var statusCode: Int
    var retryAfter: String?
    var body: Data
}

protocol PairingTransport {
    func fetchHealth(baseURL: String) async throws -> PairingHealthResult
    func claim(
        baseURL: String,
        pairingID: String,
        code: String,
        deviceLabel: String
    ) async throws -> PairingHTTPResponse
    func collect(
        baseURL: String,
        pairingID: String,
        claimSecret: String
    ) async throws -> PairingHTTPResponse
}

enum PairingRequestBody {
    static func claim(
        pairingID: String,
        code: String,
        deviceLabel: String
    ) -> [String: String] {
        [
            "pairing_id": pairingID,
            "code": code,
            "device_label": deviceLabel,
        ]
    }

    static func collect(pairingID: String, claimSecret: String) -> [String: String] {
        [
            "pairing_id": pairingID,
            "claim_secret": claimSecret,
        ]
    }
}

private final class PairingRedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

final class URLSessionPairingTransport: PairingTransport {
    private let redirectBlocker: PairingRedirectBlocker
    private let session: URLSession

    init() {
        let blocker = PairingRedirectBlocker()
        redirectBlocker = blocker
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(
            configuration: configuration,
            delegate: blocker,
            delegateQueue: nil)
    }

    func fetchHealth(baseURL: String) async throws -> PairingHealthResult {
        guard let url = PairingEndpoint.url(baseURL: baseURL, route: "/api/health") else {
            throw PairingFlowError.disallowedAddress
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let object = try? JSONSerialization.jsonObject(with: data),
              let fields = object as? [String: Any] else {
            throw PairingFlowError.requestFailed
        }
        let statusText = fields["status"] as? String
        let badStates = ["error", "failed", "offline", "stopped", "unhealthy"]
        let ok = (fields["ok"] as? Bool) != false
            && !(statusText.map { badStates.contains($0.lowercased()) } ?? false)
        var identity: BridgeIdentity?
        if let environment = fields["environment"] as? [String: Any],
           let id = environment["id"] as? String,
           let name = environment["name"] as? String {
            identity = BridgeIdentity(
                id: id,
                name: name,
                role: environment["role"] as? String)
        }
        return PairingHealthResult(ok: ok, identity: identity)
    }

    func claim(
        baseURL: String,
        pairingID: String,
        code: String,
        deviceLabel: String
    ) async throws -> PairingHTTPResponse {
        try await post(
            baseURL: baseURL,
            route: "/api/pairing/claim",
            body: PairingRequestBody.claim(
                pairingID: pairingID,
                code: code,
                deviceLabel: deviceLabel))
    }

    func collect(
        baseURL: String,
        pairingID: String,
        claimSecret: String
    ) async throws -> PairingHTTPResponse {
        try await post(
            baseURL: baseURL,
            route: "/api/pairing/collect",
            body: PairingRequestBody.collect(
                pairingID: pairingID,
                claimSecret: claimSecret))
    }

    private func post(
        baseURL: String,
        route: String,
        body: [String: String]
    ) async throws -> PairingHTTPResponse {
        guard let url = PairingEndpoint.url(baseURL: baseURL, route: route) else {
            throw PairingFlowError.disallowedAddress
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 10
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw PairingFlowError.requestFailed
        }
        return PairingHTTPResponse(
            statusCode: http.statusCode,
            retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
            body: data)
    }
}

enum PairingEndpoint {
    static func url(baseURL: String, route: String) -> URL? {
        guard var components = URLComponents(string: baseURL),
              components.query == nil,
              components.fragment == nil else {
            return nil
        }
        var path = components.path
        if path.hasSuffix("/") { path.removeLast() }
        components.path = path + route
        return components.url
    }
}

struct ExistingPairingConnection {
    var bridgeURL: String
    var environmentID: String?
}

enum PairingDuplicateCheck {
    static func validate(
        payload: PairingPayload,
        existing: [ExistingPairingConnection]
    ) throws {
        try validate(
            baseURL: payload.baseURL,
            environmentID: payload.labels.environmentID,
            existing: existing)
    }

    static func validate(
        baseURL: String,
        environmentID: String?,
        existing: [ExistingPairingConnection]
    ) throws {
        let target = canonicalAddress(baseURL)
        let duplicate = existing.contains { entry in
            if let target,
               let existingAddress = canonicalAddress(entry.bridgeURL),
               target == existingAddress {
                return true
            }
            return environmentID != nil && environmentID == entry.environmentID
        }
        if duplicate { throw PairingFlowError.duplicate }
    }

    private static func canonicalAddress(_ value: String) -> String? {
        guard let normalized = try? normalizeBridgeURL(value),
              var components = URLComponents(string: normalized) else {
            return nil
        }
        components.host = components.host?.lowercased()
        return components.string
    }
}

enum PairingPreparation {
    static func prepare(
        _ text: String,
        existing: [ExistingPairingConnection],
        now: Date = Date()
    ) throws -> PairingPayload {
        let payload = try PairingPayloadParser.parse(text, now: now)
        try PairingDuplicateCheck.validate(payload: payload, existing: existing)
        return payload
    }
}

enum PairingAccessPolicy {
    static func canVerifyChanges(scope: String?) -> Bool {
        scope == "controls"
    }

    static func requiresViewOnly(scope: String?) -> Bool {
        scope == "read"
    }
}

struct PairingCompletion {
    var identity: BridgeIdentity
    var deviceID: String
    var deviceLabel: String
    var scope: String
    var deviceCredential: String
}

struct PairingFlowRunner {
    let transport: PairingTransport
    var now: () -> Date = Date.init
    var sleep: (TimeInterval) async throws -> Void = { seconds in
        let maxSeconds = TimeInterval(UInt64.max / 1_000_000_000)
        let boundedSeconds = min(max(0, seconds), maxSeconds)
        let nanoseconds = UInt64(boundedSeconds * 1_000_000_000)
        try await Task.sleep(nanoseconds: nanoseconds)
    }
    var pollInterval: TimeInterval = 5
    var maxWaitInterval: TimeInterval = 600

    func prepare(
        _ text: String,
        existing: [ExistingPairingConnection]
    ) throws -> PairingPayload {
        try PairingPreparation.prepare(text, existing: existing, now: now())
    }

    func run(
        payload: PairingPayload,
        deviceLabel: String,
        onWaiting: () -> Void = {}
    ) async throws -> PairingCompletion {
        guard let cleanLabel = PairingPayloadParser.validateDeviceLabel(deviceLabel) else {
            throw PairingFlowError.invalidDeviceLabel
        }
        guard now().timeIntervalSince1970 < TimeInterval(payload.expiresAt) else {
            throw PairingFlowError.expired
        }

        let initialHealth: PairingHealthResult
        do {
            initialHealth = try await transport.fetchHealth(baseURL: payload.baseURL)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PairingFlowError.requestFailed
        }
        guard initialHealth.ok,
              let initialIdentity = initialHealth.identity,
              labels(payload.labels, match: initialIdentity) else {
            throw PairingFlowError.identityMismatchBeforeClaim
        }
        try Task.checkCancellation()
        guard now().timeIntervalSince1970 < TimeInterval(payload.expiresAt) else {
            throw PairingFlowError.expired
        }

        let claimResponse: PairingHTTPResponse
        do {
            claimResponse = try await transport.claim(
                baseURL: payload.baseURL,
                pairingID: payload.pairingID,
                code: payload.code,
                deviceLabel: cleanLabel)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PairingFlowError.requestFailed
        }
        guard claimResponse.statusCode == 200,
              let claimSecret = parseClaim(
                claimResponse.body,
                expectedPairingID: payload.pairingID) else {
            throw PairingFlowError.claimRefused
        }

        onWaiting()
        let timeoutAt = now().timeIntervalSince1970 + max(0, maxWaitInterval)
        let deadline = min(TimeInterval(payload.expiresAt), timeoutAt)
        var nextDelay = pollInterval
        while now().timeIntervalSince1970 < deadline {
            try Task.checkCancellation()
            let remaining = deadline - now().timeIntervalSince1970
            do {
                try await sleep(min(nextDelay, max(0, remaining)))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw PairingFlowError.requestFailed
            }
            try Task.checkCancellation()
            guard now().timeIntervalSince1970 < deadline else {
                break
            }

            let response: PairingHTTPResponse
            do {
                response = try await transport.collect(
                    baseURL: payload.baseURL,
                    pairingID: payload.pairingID,
                    claimSecret: claimSecret)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Collect is one-time. Never retry a request whose reply was lost.
                throw PairingFlowError.requestFailed
            }

            if response.statusCode == 401 {
                nextDelay = pollInterval
                onWaiting()
                continue
            }
            if response.statusCode == 429 {
                nextDelay = max(pollInterval, retryDelay(response.retryAfter))
                onWaiting()
                continue
            }
            guard response.statusCode == 200,
                  let collected = parseCollect(
                    response.body,
                    expectedLabel: cleanLabel) else {
                throw PairingFlowError.requestFailed
            }

            let finalHealth: PairingHealthResult
            do {
                finalHealth = try await transport.fetchHealth(baseURL: payload.baseURL)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw PairingFlowError.identityMismatchAfterCollect
            }
            guard finalHealth.ok,
                  let finalIdentity = finalHealth.identity,
                  finalIdentity == initialIdentity,
                  labels(payload.labels, match: finalIdentity) else {
                throw PairingFlowError.identityMismatchAfterCollect
            }
            return PairingCompletion(
                identity: finalIdentity,
                deviceID: collected.deviceID,
                deviceLabel: collected.deviceLabel,
                scope: collected.scope,
                deviceCredential: collected.credential)
        }
        if TimeInterval(payload.expiresAt) <= timeoutAt {
            throw PairingFlowError.expired
        }
        throw PairingFlowError.timedOut
    }

    private func labels(_ labels: PairingLabels, match identity: BridgeIdentity) -> Bool {
        if let id = labels.environmentID, id != identity.id { return false }
        if let name = labels.environmentName, name != identity.name { return false }
        if let role = labels.environmentRole, role != identity.role { return false }
        return true
    }

    private func parseClaim(
        _ data: Data,
        expectedPairingID: String
    ) -> String? {
        guard let fields = exactResponse(
            data,
            keys: ["ok", "pairing_id", "claim_secret", "state"]),
              jsonBoolean(fields["ok"]) == true,
              fields["pairing_id"] as? String == expectedPairingID,
              fields["state"] as? String == "claimed",
              let secret = fields["claim_secret"] as? String,
              (22...128).contains(secret.utf8.count),
              secret.utf8.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0)
                      || (48...57).contains($0) || $0 == 45 || $0 == 95
              }) else {
            return nil
        }
        return secret
    }

    private func parseCollect(
        _ data: Data,
        expectedLabel: String
    ) -> (deviceID: String, credential: String, deviceLabel: String, scope: String)? {
        guard let fields = exactResponse(
            data,
            keys: ["ok", "device_id", "credential", "label", "scope"]),
              jsonBoolean(fields["ok"]) == true,
              let deviceID = fields["device_id"] as? String,
              deviceID.utf8.count == 32,
              deviceID.utf8.allSatisfy({
                  (48...57).contains($0) || (97...102).contains($0)
              }),
              let credential = fields["credential"] as? String,
              (22...128).contains(credential.utf8.count),
              credential.utf8.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0)
                      || (48...57).contains($0) || $0 == 45 || $0 == 95
              }),
              let label = fields["label"] as? String,
              label == expectedLabel,
              let scope = fields["scope"] as? String,
              scope == "read" || scope == "controls" else {
            return nil
        }
        return (deviceID, credential, label, scope)
    }

    private func exactResponse(_ data: Data, keys: Set<String>) -> [String: Any]? {
        guard data.count <= 4_096 else { return nil }
        var scanner = JSONDuplicateKeyScanner(data: data)
        do {
            try scanner.scan()
        } catch {
            return nil
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let fields = object as? [String: Any],
              Set(fields.keys) == keys else {
            return nil
        }
        return fields
    }

    private func jsonBoolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    private func retryDelay(_ value: String?) -> TimeInterval {
        guard let value,
              !value.isEmpty,
              value.utf8.allSatisfy({ (48...57).contains($0) }),
              let seconds = Int(value) else {
            return pollInterval
        }
        return TimeInterval(max(1, seconds))
    }
}
