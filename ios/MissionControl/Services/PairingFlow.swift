import Foundation

/// Connecting this device by scanning or typing the one-time code the
/// computer shows. This file is the whole non-visual flow: the strict
/// code reader (a mirror of the bridge's own codec in
/// `bridge/pairing.py`), the confirm-first session, and the
/// claim/wait/collect engine with injected clock and transport so
/// tests are deterministic and never touch a network.
///
/// Secrets: the one-time code and the claim secret live in memory
/// only and are dropped when the flow ends, however it ends. The
/// secret the computer finally issues is handed to the caller once,
/// to go straight into the Keychain. Nothing here logs, and every
/// problem message is fixed plain words that never repeat any part
/// of a code or a reply.

// MARK: - Problems, in plain words

enum PairingProblem: Error, Equatable {
    case notAPairingCode
    case unsupportedVersion
    case codeTooLarge
    case codeMalformed
    case addressNotAllowed
    case codeExpired
    case duplicateConnection
    case invalidDeviceLabel
    case identityMismatch
    case identityChangedAfterApproval
    case finishedButNotSaved
    case refused
    case badRequest
    case unreachable
    case unexpectedAnswer
    case timedOut
    case cancelled

    var plainMessage: String {
        switch self {
        case .notAPairingCode:
            return "That isn't a connection code from the computer. Start connecting on the computer and scan or type the code it shows."
        case .unsupportedVersion:
            return "That code was made by a newer version. Update this app, then start again on the computer."
        case .codeTooLarge:
            return "That code is too long to be a connection code. Start again on the computer and use the code it shows."
        case .codeMalformed:
            return "That code couldn't be read. It may be incomplete. Start again on the computer and scan or type the whole code."
        case .addressNotAllowed:
            return "That code points to an address this app won't use. Start again on the computer and check the address it is set up with."
        case .codeExpired:
            return "That code has run out of time. Start again on the computer to get a fresh one."
        case .duplicateConnection:
            return "This device already has a connection for that computer. Remove the saved connection first, then start again on the computer."
        case .invalidDeviceLabel:
            return "Give this device a short, plain name — up to 64 characters."
        case .identityMismatch:
            return "The computer at that address isn't the one named in the code, so nothing was sent. Check the computer and start again."
        case .identityChangedAfterApproval:
            return "The computer answered as a different computer after approving, so nothing was saved. Start again on the computer."
        case .finishedButNotSaved:
            return "The computer approved this device, but the connection couldn't be checked afterwards, so nothing was saved. Start again on the computer."
        case .refused:
            return "The computer didn't accept this code. It may have run out of time or already been used. Start again on the computer."
        case .badRequest:
            return "The computer couldn't read this request. Start again on the computer."
        case .unreachable:
            return "This device couldn't reach the computer. Check both are online, then start again on the computer."
        case .unexpectedAnswer:
            return "The computer answered in a way this app doesn't understand, so nothing was saved. Start again on the computer."
        case .timedOut:
            return "This code ran out of time before approval finished. Start again on the computer."
        case .cancelled:
            return "Connecting was cancelled. Nothing was saved."
        }
    }
}

// MARK: - The offer inside a code

struct PairingLabels: Equatable {
    var environmentId: String?
    var environmentName: String?
    var environmentRole: String?

    var isEmpty: Bool {
        environmentId == nil && environmentName == nil && environmentRole == nil
    }
}

/// One checked offer. The one-time code stays in memory only and is
/// never printed: the description is fixed text.
struct PairingOffer: CustomStringConvertible {
    var baseURL: String
    var pairingId: String
    var code: String
    var expiresAt: Date
    var labels: PairingLabels

    var description: String { "PairingOffer(redacted)" }

    /// The address requests are built on: the code's address without
    /// a single trailing slash, otherwise byte for byte as given.
    var requestBaseURL: String {
        baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
    }
}

// MARK: - Strict code reader

/// Mirrors `decode_payload` and its checks in `bridge/pairing.py`:
/// exact prefix and version, size bound, base64url, a JSON object
/// with exactly the five known fields and no repeats, an HTTPS-only
/// address in the one shape the bridge accepts, valid id and code
/// shapes, a positive whole-number expiry, and plain-text labels.
enum PairingPayloadParser {
    static let prefix = "mc-pair:v1:"
    static let family = "mc-pair:"
    static let maxPayloadCharacters = 2_048
    static let maxBaseURLCharacters = 512
    static let maxLabelCharacters = 64
    static let maxExpiresAt: Int64 = 9_007_199_254_740_991 // 2^53 - 1

    static func parse(_ text: String, now: Date) throws -> PairingOffer {
        guard !text.isEmpty else { throw PairingProblem.notAPairingCode }
        guard text.unicodeScalars.count <= maxPayloadCharacters else {
            throw PairingProblem.codeTooLarge
        }
        guard text.hasPrefix(prefix) else {
            throw text.hasPrefix(family)
                ? PairingProblem.unsupportedVersion
                : PairingProblem.notAPairingCode
        }
        let encoded = String(text.dropFirst(prefix.count))
        guard !encoded.isEmpty,
              encoded.allSatisfy(isBase64URLCharacter),
              encoded.count % 4 != 1,
              let raw = decodeBase64URL(encoded),
              isValidUTF8(raw) else {
            throw PairingProblem.codeMalformed
        }
        let json: StrictJSON
        do {
            json = try StrictJSONParser.parse(String(decoding: raw, as: UTF8.self))
        } catch {
            throw PairingProblem.codeMalformed
        }
        guard case .object(let fields) = json else {
            throw PairingProblem.codeMalformed
        }
        let keys = Set(fields.map { $0.0 })
        guard keys == ["base_url", "pairing_id", "code", "expires_at", "labels"],
              case .string(let baseURL)? = json.field("base_url"),
              case .string(let pairingId)? = json.field("pairing_id"),
              case .string(let code)? = json.field("code"),
              case .number(let expiryText)? = json.field("expires_at"),
              case .object(let labelFields)? = json.field("labels") else {
            throw PairingProblem.codeMalformed
        }
        try checkBaseURL(baseURL)
        guard isValidId(pairingId), isValidTokenText(code),
              let expiry = wholeNumber(expiryText),
              expiry > 0, expiry <= maxExpiresAt else {
            throw PairingProblem.codeMalformed
        }
        var labels = PairingLabels()
        for (key, value) in labelFields {
            guard case .string(let text) = value,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.unicodeScalars.count <= maxLabelCharacters,
                  isPlainText(text) else {
                throw PairingProblem.codeMalformed
            }
            switch key {
            case "environment_id": labels.environmentId = text
            case "environment_name": labels.environmentName = text
            case "environment_role": labels.environmentRole = text
            default: throw PairingProblem.codeMalformed
            }
        }
        let expiresAt = Date(timeIntervalSince1970: TimeInterval(expiry))
        guard now < expiresAt else { throw PairingProblem.codeExpired }
        return PairingOffer(
            baseURL: baseURL,
            pairingId: pairingId,
            code: code,
            expiresAt: expiresAt,
            labels: labels)
    }

    /// A positive whole number written as plain digits only: no sign,
    /// no fraction, no exponent, no leading zero. The bridge refuses
    /// every other JSON number shape for the expiry.
    static func wholeNumber(_ text: String) -> Int64? {
        guard let first = text.first, first >= "1", first <= "9",
              text.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        return Int64(text)
    }

    // MARK: Shapes the bridge checks

    static func isValidId(_ value: String) -> Bool {
        value.count == 32 && value.allSatisfy {
            ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f")
        }
    }

    static func isValidTokenText(_ value: String) -> Bool {
        (22...128).contains(value.count) && value.allSatisfy(isBase64URLCharacter)
    }

    static func isBase64URLCharacter(_ character: Character) -> Bool {
        character.isASCII
            && (character.isLetter || character.isNumber
                || character == "-" || character == "_")
    }

    /// No controls, invisible formatting or direction marks,
    /// surrogates, private-use or unassigned characters, or line and
    /// paragraph separators — the bridge's refused categories.
    static func isPlainText(_ text: String) -> Bool {
        let refused: [Unicode.GeneralCategory] = [
            .control, .format, .surrogate, .privateUse, .unassigned,
            .lineSeparator, .paragraphSeparator,
        ]
        return text.unicodeScalars.allSatisfy {
            !refused.contains($0.properties.generalCategory)
        }
    }

    /// The bridge's device-name rule: plain text, trimmed, not blank,
    /// at most 64 characters.
    static func cleanedDeviceLabel(_ label: String) -> String? {
        guard label.unicodeScalars.count <= maxLabelCharacters * 4,
              isPlainText(label) else {
            return nil
        }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.count <= maxLabelCharacters else {
            return nil
        }
        return trimmed
    }

    private static func decodeBase64URL(_ encoded: String) -> Data? {
        var standard = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while standard.count % 4 != 0 { standard += "=" }
        return Data(base64Encoded: standard)
    }

    /// Strict UTF-8: no overlong forms, no surrogates, nothing past
    /// the last Unicode character. Foundation's lenient decoding
    /// would otherwise repair bytes the bridge refuses.
    static func isValidUTF8(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        var index = 0
        while index < bytes.count {
            let first = bytes[index]
            if first < 0x80 { index += 1; continue }
            let length: Int
            var value: UInt32
            let minimum: UInt32
            switch first {
            case 0xC2...0xDF: length = 2; value = UInt32(first & 0x1F); minimum = 0x80
            case 0xE0...0xEF: length = 3; value = UInt32(first & 0x0F); minimum = 0x800
            case 0xF0...0xF4: length = 4; value = UInt32(first & 0x07); minimum = 0x1_0000
            default: return false
            }
            guard index + length <= bytes.count else { return false }
            for offset in 1..<length {
                let byte = bytes[index + offset]
                guard byte & 0xC0 == 0x80 else { return false }
                value = (value << 6) | UInt32(byte & 0x3F)
            }
            guard value >= minimum, value <= 0x10_FFFF,
                  !(0xD800...0xDFFF).contains(value) else {
                return false
            }
            index += length
        }
        return true
    }

    // MARK: The address, exactly as the bridge checks it

    /// Only `https://`, then an ASCII host name (whose last part is
    /// not a number or a `0x` hex number), a dotted-decimal IPv4
    /// address, or a bracketed IPv6 address, an optional port with no
    /// leading zero, and an optional checked path. No user name or
    /// password, no query, no fragment, no backslash, no spaces or
    /// controls.
    static func checkBaseURL(_ value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.unicodeScalars.count <= maxBaseURLCharacters,
              value.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }),
              !value.contains("\\"), !value.contains("?"), !value.contains("#"),
              value.hasPrefix("https://") else {
            throw PairingProblem.addressNotAllowed
        }
        let rest = String(value.dropFirst("https://".count))
        let authority: String
        let path: String?
        if let slash = rest.firstIndex(of: "/") {
            authority = String(rest[..<slash])
            path = String(rest[slash...])
        } else {
            authority = rest
            path = nil
        }
        guard !authority.isEmpty, !authority.contains("@") else {
            throw PairingProblem.addressNotAllowed
        }
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else {
                throw PairingProblem.addressNotAllowed
            }
            let host = String(authority[authority.index(after: authority.startIndex)..<close])
            let tail = String(authority[authority.index(after: close)...])
            guard !host.isEmpty,
                  host.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }),
                  isValidIPv6(host) else {
                throw PairingProblem.addressNotAllowed
            }
            try checkPort(tail)
        } else {
            let pieces = authority.split(separator: ":", omittingEmptySubsequences: false)
            guard pieces.count == 1 || pieces.count == 2 else {
                throw PairingProblem.addressNotAllowed
            }
            let host = String(pieces[0])
            guard !host.isEmpty,
                  host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else {
                throw PairingProblem.addressNotAllowed
            }
            try checkHost(host)
            if pieces.count == 2 {
                try checkPort(":" + String(pieces[1]))
            }
        }
        try checkPath(path)
    }

    private static func checkPort(_ tail: String) throws {
        if tail.isEmpty { return }
        guard tail.hasPrefix(":") else { throw PairingProblem.addressNotAllowed }
        let port = String(tail.dropFirst())
        guard (1...5).contains(port.count),
              let first = port.first, first >= "1", first <= "9",
              port.allSatisfy({ $0 >= "0" && $0 <= "9" }),
              let number = Int(port), number < 65_536 else {
            throw PairingProblem.addressNotAllowed
        }
    }

    private static func checkHost(_ host: String) throws {
        if host.allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." }) {
            guard isValidIPv4(host) else { throw PairingProblem.addressNotAllowed }
            return
        }
        guard host.count <= 253 else { throw PairingProblem.addressNotAllowed }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard (1...63).contains(label.count),
                  let first = label.first, let last = label.last,
                  first.isASCII, first.isLetter || first.isNumber,
                  last.isASCII, last.isLetter || last.isNumber,
                  label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
                throw PairingProblem.addressNotAllowed
            }
        }
        // A last part that is all digits or a 0x hex number makes some
        // readers treat the whole name as an address, so it is refused
        // rather than reinterpreted.
        if let last = labels.last {
            let text = String(last)
            let allDigits = text.allSatisfy { $0 >= "0" && $0 <= "9" }
            let hexLiteral = text.count >= 2
                && text.hasPrefix("0")
                && (text.dropFirst().hasPrefix("x") || text.dropFirst().hasPrefix("X"))
                && text.dropFirst(2).allSatisfy { $0.isHexDigit }
            guard !allDigits, !hexLiteral else {
                throw PairingProblem.addressNotAllowed
            }
        }
    }

    static func isValidIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            (1...3).contains(part.count)
                && part.allSatisfy { $0 >= "0" && $0 <= "9" }
                && (part.count == 1 || !part.hasPrefix("0"))
                && (Int(part) ?? 256) <= 255
        }
    }

    static func isValidIPv6(_ host: String) -> Bool {
        var text = host
        if text.contains(".") {
            // An embedded IPv4 tail stands for the last two groups.
            guard let colon = text.lastIndex(of: ":"),
                  isValidIPv4(String(text[text.index(after: colon)...])) else {
                return false
            }
            text = String(text[...colon]) + "0:0"
        }
        func validGroup(_ group: Substring) -> Bool {
            (1...4).contains(group.count) && group.allSatisfy { $0.isHexDigit }
        }
        let halves = text.components(separatedBy: "::")
        if halves.count == 2 {
            let left = halves[0].isEmpty
                ? [] : halves[0].split(separator: ":", omittingEmptySubsequences: false)
            let right = halves[1].isEmpty
                ? [] : halves[1].split(separator: ":", omittingEmptySubsequences: false)
            return left.count + right.count <= 7
                && left.allSatisfy(validGroup)
                && right.allSatisfy(validGroup)
        }
        guard halves.count == 1 else { return false }
        let groups = text.split(separator: ":", omittingEmptySubsequences: false)
        return groups.count == 8 && groups.allSatisfy(validGroup)
    }

    /// Each path segment uses standard URL path characters or valid
    /// two-digit `%` escapes. Empty segments (other than one trailing
    /// slash), `.` and `..` segments plain or escaped, and escapes
    /// for controls, `/`, `\`, or non-ASCII bytes are refused.
    private static func checkPath(_ path: String?) throws {
        guard let path, path != "/" else { return }
        let allowed = Set("._~!$&'()*+,;=:@-")
        let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        for (index, segment) in segments.enumerated() {
            if segment.isEmpty {
                if index == segments.count - 1 { continue }
                throw PairingProblem.addressNotAllowed
            }
            var decoded = ""
            var position = segment.startIndex
            while position < segment.endIndex {
                let character = segment[position]
                if character == "%" {
                    let first = segment.index(after: position)
                    guard first < segment.endIndex else {
                        throw PairingProblem.addressNotAllowed
                    }
                    let second = segment.index(after: first)
                    guard second < segment.endIndex,
                          segment[first].isHexDigit, segment[second].isHexDigit,
                          let byte = UInt8(String(segment[first...second]), radix: 16),
                          byte >= 0x20, byte < 0x7F, byte != 0x2F, byte != 0x5C else {
                        throw PairingProblem.addressNotAllowed
                    }
                    decoded.append(Character(Unicode.Scalar(byte)))
                    position = segment.index(after: second)
                } else {
                    guard character.isASCII,
                          character.isLetter || character.isNumber
                            || allowed.contains(character) else {
                        throw PairingProblem.addressNotAllowed
                    }
                    decoded.append(character)
                    position = segment.index(after: position)
                }
            }
            guard decoded != ".", decoded != ".." else {
                throw PairingProblem.addressNotAllowed
            }
        }
    }
}

// MARK: - Strict JSON

/// Just enough JSON, read strictly: repeated fields are refused
/// (Foundation's reader silently keeps the last one, which the
/// bridge never does), numbers keep their exact written shape, and
/// nothing may follow the value.
enum StrictJSON {
    case object([(String, StrictJSON)])
    case array([StrictJSON])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    func field(_ key: String) -> StrictJSON? {
        guard case .object(let fields) = self else { return nil }
        return fields.first { $0.0 == key }?.1
    }

    var keys: Set<String> {
        guard case .object(let fields) = self else { return [] }
        return Set(fields.map { $0.0 })
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }
}

struct StrictJSONError: Error {}

struct StrictJSONParser {
    private let scalars: [Unicode.Scalar]
    private var index = 0

    static func parse(_ text: String) throws -> StrictJSON {
        var parser = StrictJSONParser(scalars: Array(text.unicodeScalars))
        parser.skipWhitespace()
        let value = try parser.parseValue(depth: 0)
        parser.skipWhitespace()
        guard parser.index == parser.scalars.count else { throw StrictJSONError() }
        return value
    }

    private var current: Unicode.Scalar? {
        index < scalars.count ? scalars[index] : nil
    }

    private mutating func skipWhitespace() {
        while let scalar = current,
              scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" {
            index += 1
        }
    }

    private mutating func expect(_ scalar: Unicode.Scalar) throws {
        guard current == scalar else { throw StrictJSONError() }
        index += 1
    }

    private mutating func parseValue(depth: Int) throws -> StrictJSON {
        guard depth <= 16, let scalar = current else { throw StrictJSONError() }
        switch scalar {
        case "{":
            index += 1
            var fields: [(String, StrictJSON)] = []
            skipWhitespace()
            if current == "}" { index += 1; return .object(fields) }
            while true {
                skipWhitespace()
                let key = try parseString()
                guard !fields.contains(where: { $0.0 == key }) else {
                    throw StrictJSONError()
                }
                skipWhitespace()
                try expect(":")
                skipWhitespace()
                fields.append((key, try parseValue(depth: depth + 1)))
                skipWhitespace()
                if current == "," { index += 1; continue }
                try expect("}")
                return .object(fields)
            }
            throw StrictJSONError()
        case "[":
            index += 1
            var items: [StrictJSON] = []
            skipWhitespace()
            if current == "]" { index += 1; return .array(items) }
            while true {
                skipWhitespace()
                items.append(try parseValue(depth: depth + 1))
                skipWhitespace()
                if current == "," { index += 1; continue }
                try expect("]")
                return .array(items)
            }
            throw StrictJSONError()
        case "\"":
            return .string(try parseString())
        case "t":
            try expectWord("true")
            return .bool(true)
        case "f":
            try expectWord("false")
            return .bool(false)
        case "n":
            try expectWord("null")
            return .null
        default:
            return .number(try parseNumber())
        }
    }

    private mutating func expectWord(_ word: String) throws {
        for scalar in word.unicodeScalars { try expect(scalar) }
    }

    private mutating func parseString() throws -> String {
        try expect("\"")
        var result = ""
        while let scalar = current {
            index += 1
            switch scalar {
            case "\"":
                return result
            case "\\":
                guard let escape = current else { throw StrictJSONError() }
                index += 1
                switch escape {
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                case "/": result.append("/")
                case "b": result.unicodeScalars.append(Unicode.Scalar(UInt8(8)))
                case "f": result.unicodeScalars.append(Unicode.Scalar(UInt8(12)))
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                case "u":
                    let first = try parseHexQuad()
                    if (0xD800...0xDBFF).contains(first) {
                        try expect("\\")
                        try expect("u")
                        let second = try parseHexQuad()
                        guard (0xDC00...0xDFFF).contains(second) else {
                            throw StrictJSONError()
                        }
                        let value = 0x1_0000
                            + ((first - 0xD800) << 10) + (second - 0xDC00)
                        guard let combined = Unicode.Scalar(value) else {
                            throw StrictJSONError()
                        }
                        result.unicodeScalars.append(combined)
                    } else {
                        guard !(0xDC00...0xDFFF).contains(first),
                              let single = Unicode.Scalar(first) else {
                            throw StrictJSONError()
                        }
                        result.unicodeScalars.append(single)
                    }
                default:
                    throw StrictJSONError()
                }
            default:
                guard scalar.value >= 0x20 else { throw StrictJSONError() }
                result.unicodeScalars.append(scalar)
            }
        }
        throw StrictJSONError()
    }

    private mutating func parseHexQuad() throws -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let scalar = current else { throw StrictJSONError() }
            index += 1
            let digit: UInt32
            switch scalar.value {
            case 0x30...0x39: digit = scalar.value - 0x30
            case 0x41...0x46: digit = scalar.value - 0x41 + 10
            case 0x61...0x66: digit = scalar.value - 0x61 + 10
            default: throw StrictJSONError()
            }
            value = (value << 4) | digit
        }
        return value
    }

    private mutating func parseNumber() throws -> String {
        let start = index
        if current == "-" { index += 1 }
        guard let first = current, (0x30...0x39).contains(first.value) else {
            throw StrictJSONError()
        }
        if first == "0" {
            index += 1
        } else {
            while let scalar = current, (0x30...0x39).contains(scalar.value) {
                index += 1
            }
        }
        if current == "." {
            index += 1
            guard let scalar = current, (0x30...0x39).contains(scalar.value) else {
                throw StrictJSONError()
            }
            while let scalar = current, (0x30...0x39).contains(scalar.value) {
                index += 1
            }
        }
        if current == "e" || current == "E" {
            index += 1
            if current == "+" || current == "-" { index += 1 }
            guard let scalar = current, (0x30...0x39).contains(scalar.value) else {
                throw StrictJSONError()
            }
            while let scalar = current, (0x30...0x39).contains(scalar.value) {
                index += 1
            }
        }
        var text = ""
        text.unicodeScalars.append(contentsOf: scalars[start..<index])
        return text
    }
}

// MARK: - Transport

struct PairingHTTPResponse {
    var statusCode: Int
    var body: Data
    var retryAfterSeconds: TimeInterval?
}

protocol PairingTransport {
    func send(_ request: URLRequest) async throws -> PairingHTTPResponse
}

struct URLSessionPairingTransport: PairingTransport {
    func send(_ request: URLRequest) async throws -> PairingHTTPResponse {
        // Never follow a redirect: the code and the claim secret go
        // only to the address the person confirmed, and the health
        // identity checked first must be the server claimed against.
        // A refused redirect surfaces its 3xx answer, which the
        // engine treats as a failure; the final address is checked
        // too. Default TLS validation is untouched.
        let (data, response) = try await URLSession.shared.data(
            for: request, delegate: RedirectGuard.delegate)
        guard RedirectGuard.finalURLMatches(
                requested: request.url, final: response.url),
              let http = response as? HTTPURLResponse else {
            throw PairingProblem.unexpectedAnswer
        }
        var retryAfter: TimeInterval?
        if let text = http.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespaces),
           let seconds = Int(text), seconds > 0 {
            retryAfter = TimeInterval(seconds)
        }
        return PairingHTTPResponse(
            statusCode: http.statusCode, body: data, retryAfterSeconds: retryAfter)
    }
}

// MARK: - Success

/// What a finished connection hands back, once. The issued secret
/// goes straight to the Keychain; the description never shows it.
struct PairingSuccess: CustomStringConvertible {
    var address: String
    var suggestedName: String
    var identity: BridgeIdentity?
    var metadata: PairedDeviceMetadata
    var issuedSecret: String

    var description: String { "PairingSuccess(redacted)" }
}

// MARK: - Engine

/// Claim, wait, collect — after the person's explicit tap, never
/// before. The computer's identity is checked against the code's
/// labels before anything is claimed and again after approval,
/// before anything is saved. Polling is bounded well inside the
/// bridge's rate limit (one claim, then about every five seconds,
/// honouring `Retry-After`, never past the code's expiry), and a
/// generic refusal while the code is still live is only ever read
/// as "still waiting": the bridge deliberately does not say whether
/// approval is pending, was declined, or is gone, and neither do we.
struct PairingEngine {
    var transport: PairingTransport = URLSessionPairingTransport()
    var now: () -> Date = { Date() }
    var sleep: (TimeInterval) async throws -> Void = { seconds in
        try await Task.sleep(for: .seconds(seconds))
    }
    var isCancelled: () -> Bool = { Task.isCancelled }
    var pollInterval: TimeInterval = 5

    func connect(
        offer: PairingOffer,
        deviceLabel: String,
        existing: [EnvironmentEntry] = []
    ) async throws -> PairingSuccess {
        try checkLive(offer)
        let before = try await fetchHealth(offer)
        guard identity(before, matches: offer.labels) else {
            throw PairingProblem.identityMismatch
        }
        // A real code may name no computer at all, so the identity
        // the computer itself just reported is checked against the
        // saved connections here, before anything is claimed: a
        // known computer at another address must not burn the
        // one-time code and only fail when saving.
        guard !PairingSession.conflicts(
            address: offer.baseURL,
            environmentId: before.id ?? offer.labels.environmentId,
            with: existing) else {
            throw PairingProblem.duplicateConnection
        }
        let claimSecret = try await claim(offer: offer, deviceLabel: deviceLabel)
        let collected = try await collect(
            offer: offer, claimSecret: claimSecret, deviceLabel: deviceLabel)

        // The computer has issued this device's secret exactly once.
        // Check it is still the computer that was confirmed before
        // anything is saved; any doubt discards the secret unsaved.
        let after: PairingHealth
        do {
            after = try await fetchHealth(offer)
        } catch let problem as PairingProblem where problem == .cancelled {
            throw problem
        } catch {
            throw PairingProblem.finishedButNotSaved
        }
        guard identity(after, matches: offer.labels),
              before.id == nil || after.id == before.id else {
            throw PairingProblem.identityChangedAfterApproval
        }
        // An identity that only appears now is still checked before
        // anything is saved, so the issued secret is discarded
        // rather than kept beside a connection that already exists.
        guard !PairingSession.conflicts(
            address: offer.baseURL,
            environmentId: after.id ?? offer.labels.environmentId,
            with: existing) else {
            throw PairingProblem.duplicateConnection
        }

        var identity: BridgeIdentity?
        if let id = after.id {
            // The id is kept even when the computer reports no name,
            // so later duplicate and mismatch checks can never be
            // skipped for want of a name.
            identity = BridgeIdentity(
                id: id,
                name: after.name ?? offer.labels.environmentName ?? "My computer",
                role: after.role)
        }
        return PairingSuccess(
            address: offer.requestBaseURL,
            suggestedName: after.name ?? offer.labels.environmentName ?? "My computer",
            identity: identity,
            metadata: PairedDeviceMetadata(
                deviceId: collected.deviceId,
                label: collected.label,
                scope: collected.level,
                authKind: .paired),
            issuedSecret: collected.issuedSecret)
    }

    // MARK: Steps

    private struct PairingHealth {
        var id: String?
        var name: String?
        var role: String?
    }

    private func fetchHealth(_ offer: PairingOffer) async throws -> PairingHealth {
        let response = try await send(request(offer: offer, path: "/api/health", body: nil))
        guard response.statusCode == 200,
              let json = strictObject(response.body),
              case .bool(true)? = json.field("ok") else {
            throw response.statusCode == 200
                ? PairingProblem.unexpectedAnswer : PairingProblem.unreachable
        }
        var health = PairingHealth()
        if let environment = json.field("environment") {
            guard case .object = environment else {
                throw PairingProblem.unexpectedAnswer
            }
            func present(_ key: String) -> String? {
                guard let value = environment.field(key)?.stringValue,
                      !value.isEmpty else {
                    return nil
                }
                return value
            }
            health.id = present("id")
            health.name = present("name")
            health.role = present("role")
        }
        return health
    }

    private func identity(_ health: PairingHealth, matches labels: PairingLabels) -> Bool {
        if let expected = labels.environmentId, health.id != expected { return false }
        if let expected = labels.environmentName, health.name != expected { return false }
        if let expected = labels.environmentRole, health.role != expected { return false }
        return true
    }

    private func claim(offer: PairingOffer, deviceLabel: String) async throws -> String {
        while true {
            try checkLive(offer)
            let response = try await send(request(
                offer: offer,
                path: "/api/pairing/claim",
                body: [
                    "pairing_id": offer.pairingId,
                    "code": offer.code,
                    "device_label": deviceLabel,
                ]))
            switch response.statusCode {
            case 200:
                // Exactly ok, pairing_id, claim_secret, state="claimed".
                guard let json = strictObject(response.body),
                      json.keys == ["ok", "pairing_id", "claim_secret", "state"],
                      case .bool(true)? = json.field("ok"),
                      json.field("pairing_id")?.stringValue == offer.pairingId,
                      json.field("state")?.stringValue == "claimed",
                      let secret = json.field("claim_secret")?.stringValue,
                      PairingPayloadParser.isValidTokenText(secret) else {
                    throw PairingProblem.unexpectedAnswer
                }
                return secret
            case 429:
                // The bridge rate-limits before the claim itself, so
                // nothing was claimed; wait as told, inside the
                // code's life, then ask once more.
                try await wait(retryDelay(response), offer: offer)
            case 400:
                throw PairingProblem.badRequest
            case 401:
                throw PairingProblem.refused
            default:
                throw PairingProblem.unexpectedAnswer
            }
        }
        throw PairingProblem.timedOut
    }

    private struct Collected {
        var deviceId: String
        var issuedSecret: String
        var label: String
        var level: PairedAccessLevel
    }

    private func collect(
        offer: PairingOffer,
        claimSecret: String,
        deviceLabel: String
    ) async throws -> Collected {
        while true {
            try checkLive(offer)
            // A lost reply here can mean the one-time secret was
            // already issued and is gone, so a network failure ends
            // the flow plainly instead of asking again.
            let response = try await send(request(
                offer: offer,
                path: "/api/pairing/collect",
                body: [
                    "pairing_id": offer.pairingId,
                    "claim_secret": claimSecret,
                ]))
            switch response.statusCode {
            case 200:
                // Exactly ok, device_id, credential, label, scope.
                guard let json = strictObject(response.body),
                      json.keys == ["ok", "device_id", "credential", "label", "scope"],
                      case .bool(true)? = json.field("ok"),
                      let deviceId = json.field("device_id")?.stringValue,
                      PairingPayloadParser.isValidId(deviceId),
                      let secret = json.field("credential")?.stringValue,
                      PairingPayloadParser.isValidTokenText(secret),
                      json.field("label")?.stringValue == deviceLabel,
                      let levelText = json.field("scope")?.stringValue,
                      let level = PairedAccessLevel(rawValue: levelText) else {
                    throw PairingProblem.finishedButNotSaved
                }
                return Collected(
                    deviceId: deviceId,
                    issuedSecret: secret,
                    label: deviceLabel,
                    level: level)
            case 401:
                // Still waiting, declined, expired, and already
                // collected are one indistinguishable answer. While
                // the code is live this is only "still waiting".
                try await wait(pollInterval, offer: offer)
            case 429:
                try await wait(retryDelay(response), offer: offer)
            case 400:
                throw PairingProblem.badRequest
            default:
                throw PairingProblem.unexpectedAnswer
            }
        }
        throw PairingProblem.timedOut
    }

    // MARK: Plumbing

    private func checkLive(_ offer: PairingOffer) throws {
        if isCancelled() { throw PairingProblem.cancelled }
        if now() >= offer.expiresAt { throw PairingProblem.timedOut }
    }

    private func retryDelay(_ response: PairingHTTPResponse) -> TimeInterval {
        max(1, response.retryAfterSeconds ?? pollInterval)
    }

    /// Sleeps only if the next ask would still land inside the code's
    /// life; otherwise the code has run out of time.
    private func wait(_ seconds: TimeInterval, offer: PairingOffer) async throws {
        if isCancelled() { throw PairingProblem.cancelled }
        guard now().addingTimeInterval(seconds) < offer.expiresAt else {
            throw PairingProblem.timedOut
        }
        do {
            try await sleep(seconds)
        } catch {
            throw PairingProblem.cancelled
        }
        if isCancelled() { throw PairingProblem.cancelled }
    }

    private func send(_ request: URLRequest) async throws -> PairingHTTPResponse {
        do {
            return try await transport.send(request)
        } catch let problem as PairingProblem {
            throw problem
        } catch is CancellationError {
            throw PairingProblem.cancelled
        } catch {
            if isCancelled() { throw PairingProblem.cancelled }
            throw PairingProblem.unreachable
        }
    }

    private func request(
        offer: PairingOffer,
        path: String,
        body: [String: String]?
    ) -> URLRequest {
        // The address was checked when the code was read, so this
        // join always forms a URL; the fallback only satisfies the
        // compiler and is never sent to.
        let url = URL(string: offer.requestBaseURL + path)
            ?? URL(string: "https://invalid.invalid")!
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 10
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(
                withJSONObject: body, options: [.sortedKeys])
        } else {
            request.httpMethod = "GET"
        }
        return request
    }

    private func strictObject(_ data: Data) -> StrictJSON? {
        guard data.count <= 16_384,
              PairingPayloadParser.isValidUTF8(data),
              let json = try? StrictJSONParser.parse(String(decoding: data, as: UTF8.self)),
              case .object = json else {
            return nil
        }
        return json
    }
}

// MARK: - Confirm-first session

/// What the person is shown before anything is sent: which computer,
/// at which address, and until when the code lives. No secret is in
/// here.
struct PairingConfirmation: Equatable {
    var computerName: String
    var address: String
    var expiresAt: Date
}

/// One connecting attempt. Reading a scanned or typed code never
/// makes a network call, claims, connects, or replaces a saved
/// connection; only `confirm`, called from the person's explicit
/// tap, talks to the computer. The offer — and the one-time code in
/// it — is dropped when the attempt ends, however it ends.
final class PairingSession {
    private let engine: PairingEngine
    private var offer: PairingOffer?
    private(set) var confirmation: PairingConfirmation?

    init(engine: PairingEngine = PairingEngine()) {
        self.engine = engine
    }

    @discardableResult
    func submit(
        text: String,
        existing: [EnvironmentEntry]
    ) throws -> PairingConfirmation {
        offer = nil
        confirmation = nil
        // A pasted code may carry a trailing newline; the code itself
        // is then read strictly, exactly as scanned.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let checked = try PairingPayloadParser.parse(trimmed, now: engine.now())
        guard !Self.conflicts(checked, with: existing) else {
            throw PairingProblem.duplicateConnection
        }
        offer = checked
        let summary = PairingConfirmation(
            computerName: checked.labels.environmentName ?? "Your computer",
            address: checked.baseURL,
            expiresAt: checked.expiresAt)
        confirmation = summary
        return summary
    }

    func confirm(
        deviceLabel: String,
        existing: [EnvironmentEntry]
    ) async throws -> PairingSuccess {
        guard let offer else { throw PairingProblem.codeMalformed }
        // A name the person can fix keeps the offer; everything past
        // this point ends the attempt one way or another.
        guard let label = PairingPayloadParser.cleanedDeviceLabel(deviceLabel) else {
            throw PairingProblem.invalidDeviceLabel
        }
        self.offer = nil
        confirmation = nil
        guard !Self.conflicts(offer, with: existing) else {
            throw PairingProblem.duplicateConnection
        }
        guard engine.now() < offer.expiresAt else {
            throw PairingProblem.codeExpired
        }
        return try await engine.connect(
            offer: offer, deviceLabel: label, existing: existing)
    }

    func abandon() {
        offer = nil
        confirmation = nil
    }

    /// A saved connection for the same address or the same computer
    /// identity blocks connecting: the person removes it first, and
    /// nothing is ever silently replaced.
    static func conflicts(_ offer: PairingOffer, with existing: [EnvironmentEntry]) -> Bool {
        conflicts(
            address: offer.baseURL,
            environmentId: offer.labels.environmentId,
            with: existing)
    }

    static func conflicts(
        address: String,
        environmentId: String?,
        with existing: [EnvironmentEntry]
    ) -> Bool {
        let canonical = canonicalAddress(address)
        return existing.contains { entry in
            if canonicalAddress(entry.bridgeUrl) == canonical { return true }
            if let environmentId,
               entry.identity?.id == environmentId || entry.id == environmentId {
                return true
            }
            return false
        }
    }

    /// One spelling for an address: lower-cased scheme and host, no
    /// default port, no trailing slash, no query or fragment.
    static func canonicalAddress(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty else {
            return trimmed.lowercased()
        }
        components.scheme = scheme
        components.host = host
        if (scheme == "https" && components.port == 443)
            || (scheme == "http" && components.port == 80) {
            components.port = nil
        }
        components.query = nil
        components.fragment = nil
        while components.path.hasSuffix("/") { components.path.removeLast() }
        return components.string ?? trimmed.lowercased()
    }
}
