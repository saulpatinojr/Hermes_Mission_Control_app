import Foundation

enum NativePushRegistrationError: Error {
    case unsupported
    case failed
}

struct NativePushRegistrationClient {
    static let route = "/api/push/subscription"
    static let registerMethod = "PUT"
    static let unregisterMethod = "DELETE"

    static func makeRegisterRequest(
        baseURLString: String,
        bridgeToken: String,
        body: NativePushRegistrationBody,
        authKind: BridgeAuthKind = .legacy
    ) throws -> URLRequest {
        try makeRequest(
            method: registerMethod,
            baseURLString: baseURLString,
            bridgeToken: bridgeToken,
            body: body,
            authKind: authKind)
    }

    static func makeUnregisterRequest(
        baseURLString: String,
        bridgeToken: String,
        body: NativePushUnregistrationBody,
        authKind: BridgeAuthKind = .legacy
    ) throws -> URLRequest {
        try makeRequest(
            method: unregisterMethod,
            baseURLString: baseURLString,
            bridgeToken: bridgeToken,
            body: body,
            authKind: authKind)
    }

    /// Registers this device. Returns whether the bridge can send to it yet.
    func register(
        baseURLString: String,
        bridgeToken: String,
        body: NativePushRegistrationBody,
        authKind: BridgeAuthKind = .legacy
    ) async throws -> Bool {
        let request = try Self.makeRegisterRequest(
            baseURLString: baseURLString,
            bridgeToken: bridgeToken,
            body: body,
            authKind: authKind)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try validatedResponse(response)
        if Self.isUnsupported(statusCode: http.statusCode, authKind: authKind) {
            throw NativePushRegistrationError.unsupported
        }
        guard (200..<300).contains(http.statusCode),
              let result = try? JSONDecoder().decode(NativePushRegistrationResponse.self, from: data),
              result.registered else {
            throw NativePushRegistrationError.failed
        }
        return result.sending ?? false
    }

    func unregister(
        baseURLString: String,
        bridgeToken: String,
        body: NativePushUnregistrationBody,
        authKind: BridgeAuthKind = .legacy
    ) async throws {
        let request = try Self.makeUnregisterRequest(
            baseURLString: baseURLString,
            bridgeToken: bridgeToken,
            body: body,
            authKind: authKind)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try validatedResponse(response)
        if Self.isAlreadyRemoved(statusCode: http.statusCode, authKind: authKind) { return }
        if Self.isUnsupported(statusCode: http.statusCode, authKind: authKind) {
            throw NativePushRegistrationError.unsupported
        }
        guard (200..<300).contains(http.statusCode),
              let result = try? JSONDecoder().decode(NativePushRegistrationResponse.self, from: data),
              !result.registered else {
            throw NativePushRegistrationError.failed
        }
    }

    private static func makeRequest<Body: Encodable>(
        method: String,
        baseURLString: String,
        bridgeToken: String,
        body: Body,
        authKind: BridgeAuthKind
    ) throws -> URLRequest {
        var request = try BridgeClient.makeReadRequest(
            baseURLString: baseURLString,
            path: route,
            token: bridgeToken,
            authKind: authKind)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private func validatedResponse(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else {
            throw NativePushRegistrationError.failed
        }
        return http
    }

    /// A bridge from before approved devices could register answers them
    /// with 403.
    static func isUnsupported(statusCode: Int, authKind: BridgeAuthKind) -> Bool {
        [404, 405, 501].contains(statusCode) || (authKind == .paired && statusCode == 403)
    }

    /// Once the computer has removed a device's access, it has forgotten the
    /// device's notifications too, and answers with 401.
    static func isAlreadyRemoved(statusCode: Int, authKind: BridgeAuthKind) -> Bool {
        authKind == .paired && statusCode == 401
    }
}
