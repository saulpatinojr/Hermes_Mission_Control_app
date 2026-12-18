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

    func register(
        baseURLString: String,
        bridgeToken: String,
        body: NativePushRegistrationBody,
        authKind: BridgeAuthKind = .legacy
    ) async throws {
        let request = try Self.makeRegisterRequest(
            baseURLString: baseURLString,
            bridgeToken: bridgeToken,
            body: body,
            authKind: authKind)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try validatedResponse(response)
        if isUnsupportedStatus(http.statusCode) {
            throw NativePushRegistrationError.unsupported
        }
        guard (200..<300).contains(http.statusCode),
              let result = try? JSONDecoder().decode(NativePushRegistrationResponse.self, from: data),
              result.registered else {
            throw NativePushRegistrationError.failed
        }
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
        if isUnsupportedStatus(http.statusCode) {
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
        // The notification route accepts only connections added the
        // original way. An approved device's issued secret is never
        // put on it — not to register, and not to unregister either.
        guard authKind == .legacy else {
            throw NativePushRegistrationError.unsupported
        }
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

    private func isUnsupportedStatus(_ statusCode: Int) -> Bool {
        statusCode == 404 || statusCode == 405 || statusCode == 501
    }
}
