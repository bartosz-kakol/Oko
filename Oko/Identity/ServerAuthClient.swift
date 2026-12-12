import Foundation

/// A proxy session (access + refresh token).
nonisolated struct AuthSession: Codable, Sendable, Equatable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userId: String
}

nonisolated enum AuthClientError: Error, Sendable {
    case notConfigured
    case invalidResponse
    /// `code` is the error envelope's code, or empty if the body had none.
    case http(status: Int, code: String)
    case transport(URLError)
}

/// The proxy's auth endpoints: Sign in with Apple, refresh, and sign-out.
/// The proxy verifies the Apple identity token itself and issues its own tokens.
nonisolated final class ServerAuthClient: Sendable {
    private let config: AppConfig
    private let session: URLSession

    init(config: AppConfig) {
        self.config = config
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
    }

    /// `POST /v1/auth/apple` with the Apple identity token and the raw nonce.
    func signInWithApple(idToken: String, rawNonce: String) async throws -> AuthSession {
        try await tokenRequest(path: "auth/apple", body: ["identity_token": idToken, "nonce": rawNonce])
    }

    /// `POST /v1/auth/refresh`. The proxy rotates the refresh token.
    func refresh(refreshToken: String) async throws -> AuthSession {
        try await tokenRequest(path: "auth/refresh", body: ["refresh_token": refreshToken])
    }

    /// `POST /v1/auth/logout` revokes the refresh token. Failures are ignored by callers.
    func signOut(refreshToken: String) async {
        guard let request = try? makeRequest(path: "auth/logout", body: ["refresh_token": refreshToken]) else { return }
        _ = try? await session.data(for: request)
    }

    private struct TokenResponse: Decodable {
        struct User: Decodable { let id: String }
        let access_token: String
        let refresh_token: String
        let expires_in: Double
        let user: User
    }

    private func makeRequest(path: String, body: [String: String]) throws -> URLRequest {
        guard let base = config.apiBaseURL else { throw AuthClientError.notConfigured }
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private func tokenRequest(path: String, body: [String: String]) async throws -> AuthSession {
        let request = try makeRequest(path: path, body: body)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw AuthClientError.transport(error)
        }
        guard let http = response as? HTTPURLResponse else { throw AuthClientError.invalidResponse }
        guard http.statusCode == 200 else {
            struct Envelope: Decodable {
                struct Inner: Decodable { let code: String }
                let error: Inner
            }
            let code = (try? JSONDecoder().decode(Envelope.self, from: data))?.error.code ?? ""
            throw AuthClientError.http(status: http.statusCode, code: code)
        }
        guard let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data) else { throw AuthClientError.invalidResponse }
        return AuthSession(
            accessToken: decoded.access_token,
            refreshToken: decoded.refresh_token,
            expiresAt: Date().addingTimeInterval(decoded.expires_in),
            userId: decoded.user.id
        )
    }
}
