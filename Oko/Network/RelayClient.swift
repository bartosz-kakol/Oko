import Foundation
import OkoKit

/// Error codes of the proxy's error envelope.
nonisolated enum RelayErrorCode: String, Sendable, Codable {
    case invalidRequest = "invalid_request"
    case unauthenticated
    case attestationRequired = "attestation_required"
    case assertionInvalid = "assertion_invalid"
    case banned
    case challengeInvalid = "challenge_invalid"
    case payloadTooLarge = "payload_too_large"
    case upstreamRateLimited = "upstream_rate_limited"
    case upstreamError = "upstream_error"
    case upstreamOverloaded = "upstream_overloaded"
    case rateLimited = "rate_limited"
    case `internal`
}

nonisolated enum RelayError: Error, Sendable, Equatable {
    case relay(RelayErrorCode, status: Int)
    case offline
    case timeout
    case notConfigured
    case notSignedIn
    case attestationUnsupported
    case invalidResponse
    case transport(String)

    /// Maps a turn failure to the localized transcript message key.
    var userMessageKey: String {
        switch self {
        case .offline: "error.offline"
        case .timeout: "error.timeout"
        case .relay(.upstreamOverloaded, _): "error.upstream_overloaded"
        default: "error.upstream"
        }
    }

    static func from(_ error: Error) -> RelayError {
        if let relay = error as? RelayError { return relay }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .offline
            case .timedOut:
                return .timeout
            default:
                return .transport(urlError.code.rawValue.description)
            }
        }
        if let auth = error as? AuthClientError {
            switch auth {
            case .transport(let urlError): return from(urlError)
            case .notConfigured: return .notConfigured
            default: return .relay(.unauthenticated, status: 401)
            }
        }
        return .transport(String(describing: type(of: error)))
    }
}

/// Supplies a valid proxy access token (refreshing when it expires within 60 s).
nonisolated protocol AccessTokenProviding: Sendable {
    func accessToken(forceRefresh: Bool) async throws -> String
}

/// Plain `URLSession` access to the proxy's `/v1` endpoints. Ephemeral: no disk cache.
nonisolated final class RelayClient: Sendable {
    let config: AppConfig
    let tokens: any AccessTokenProviding
    let session: URLSession

    init(config: AppConfig, tokens: any AccessTokenProviding) {
        self.config = config
        self.tokens = tokens
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
    }

    func url(for path: String, query: [URLQueryItem] = []) throws -> URL {
        guard let base = config.apiBaseURL else { throw RelayError.notConfigured }
        var components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw RelayError.notConfigured }
        return url
    }

    /// A request with, when `authenticated`, the bearer token.
    func makeRequest(path: String, query: [URLQueryItem] = [], method: String, body: Data?, authenticated: Bool, forceRefresh: Bool = false) async throws -> URLRequest {
        var request = URLRequest(url: try url(for: path, query: query))
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if authenticated {
            let token = try await tokens.accessToken(forceRefresh: forceRefresh)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Parses `{ "error": { "code": … } }` into a `RelayError`.
    static func error(status: Int, data: Data) -> RelayError {
        struct Envelope: Decodable {
            struct Inner: Decodable { let code: String }
            let error: Inner
        }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
           let code = RelayErrorCode(rawValue: envelope.error.code) {
            return .relay(code, status: status)
        }
        switch status {
        case 401: return .relay(.unauthenticated, status: status)
        case 403: return .relay(.banned, status: status)
        case 413: return .relay(.payloadTooLarge, status: status)
        case 429: return .relay(.upstreamRateLimited, status: status)
        case 503: return .relay(.upstreamOverloaded, status: status)
        case 400: return .relay(.invalidRequest, status: status)
        default: return .relay(status >= 500 ? .upstreamError : .internal, status: status)
        }
    }

    /// Sends a JSON request and decodes a JSON response, retrying once after `401 unauthenticated`.
    func sendJSON<Response: Decodable>(path: String, method: String = "POST", body: Data?, authenticated: Bool) async throws -> Response {
        var refreshed = false
        while true {
            let request = try await makeRequest(path: path, method: method, body: body, authenticated: authenticated, forceRefresh: refreshed)
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                throw RelayError.from(error)
            }
            guard let http = response as? HTTPURLResponse else { throw RelayError.invalidResponse }
            if http.statusCode == 200 {
                do {
                    return try JSONDecoder().decode(Response.self, from: data)
                } catch {
                    throw RelayError.invalidResponse
                }
            }
            let error = Self.error(status: http.statusCode, data: data)
            if error == .relay(.unauthenticated, status: 401), authenticated, !refreshed {
                refreshed = true
                continue
            }
            throw error
        }
    }

    // MARK: Endpoints

    struct ChallengeResponse: Decodable, Sendable {
        let challenge: String
        let expires_at: String?
    }

    struct OKResponse: Decodable, Sendable {
        let ok: Bool
    }

    /// `POST /attest-challenge`.
    func attestChallenge() async throws -> Data {
        let response: ChallengeResponse = try await sendJSON(path: "attest-challenge", body: nil, authenticated: true)
        guard let data = Data(base64Encoded: response.challenge) else { throw RelayError.invalidResponse }
        return data
    }

    /// `POST /attest-register`.
    func attestRegister(keyId: String, attestation: Data, challenge: Data) async throws {
        let body = try JSONEncoder().encode([
            "key_id": keyId,
            "attestation": attestation.base64EncodedString(),
            "challenge": challenge.base64EncodedString(),
        ])
        let _: OKResponse = try await sendJSON(path: "attest-register", body: body, authenticated: true)
    }

    /// `POST /delete-account` with a fresh Sign in with Apple authorization code.
    func deleteAccount(appleAuthorizationCode: String) async throws {
        let body = try JSONEncoder().encode(["apple_authorization_code": appleAuthorizationCode])
        let _: OKResponse = try await sendJSON(path: "delete-account", body: body, authenticated: true)
    }

    /// `GET /voices` (no auth).
    func voices() async throws -> VoiceCatalog {
        try await sendJSON(path: "voices", method: "GET", body: nil, authenticated: false)
    }
}

/// The voice catalog served by the proxy. A voice can be shared between languages.
nonisolated struct VoiceCatalog: Decodable, Sendable, Equatable {
    struct Voice: Decodable, Sendable, Equatable, Identifiable, Hashable {
        let id: String
        let displayName: String
        let languages: [String]
        let sampleURLs: [String: URL]

        func supports(_ language: AssistantLanguage) -> Bool {
            languages.contains(language.rawValue)
        }

        func sampleURL(for language: AssistantLanguage) -> URL? {
            sampleURLs[language.rawValue]
        }

        private enum CodingKeys: String, CodingKey {
            case id
            case displayName = "display_name"
            case languages
            case sampleURLs = "sample_urls"
        }
    }

    /// The voice each language starts on, by language code.
    let defaults: [String: String]
    let voices: [Voice]
}
