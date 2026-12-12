import os
import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import OkoKit

/// Sign in with Apple → proxy-issued tokens. The only login method.
@Observable
final class AuthService {
    enum State: Equatable {
        case signedOut
        case signedIn(userId: String)
    }

    private(set) var state: State = .signedOut
    private(set) var isWorking = false
    var lastErrorMessage: String?

    @ObservationIgnored private let client: ServerAuthClient
    @ObservationIgnored private let config: AppConfig
    @ObservationIgnored private var session: AuthSession?
    @ObservationIgnored private var currentRawNonce: String?
    @ObservationIgnored private var refreshTask: Task<AuthSession, Error>?
    @ObservationIgnored private var reauthCoordinator: AppleReauthorizationCoordinator?
    /// Called after a local sign-out (ends any session, optionally wipes settings).
    @ObservationIgnored var onSignOut: ((_ wipe: Bool) -> Void)?
    /// Called after sign-in (eager App Attest registration).
    @ObservationIgnored var onSignIn: (() -> Void)?

    init(config: AppConfig) {
        self.config = config
        client = ServerAuthClient(config: config)
        if config.isUITestMode {
            session = AuthSession(accessToken: "ui-test", refreshToken: "ui-test", expiresAt: .distantFuture, userId: "00000000-0000-0000-0000-000000000000")
            state = .signedIn(userId: "00000000-0000-0000-0000-000000000000")
        } else if let data = KeychainStore.data(for: KeychainStore.Keys.authSession),
                  let stored = try? JSONDecoder().decode(AuthSession.self, from: data) {
            session = stored
            state = .signedIn(userId: stored.userId)
        }
    }

    var isSignedIn: Bool {
        if case .signedIn = state { return true }
        return false
    }

    var userId: String? {
        if case .signedIn(let id) = state { return id }
        return nil
    }

    // MARK: Sign in with Apple

    /// Configures the Apple ID request: no name or email, hashed nonce.
    func prepare(_ request: ASAuthorizationAppleIDRequest) {
        let rawNonce = Self.makeRawNonce()
        currentRawNonce = rawNonce
        request.requestedScopes = []
        request.nonce = Self.sha256Hex(rawNonce)
    }

    func handleAuthorization(_ result: Result<ASAuthorization, Error>) async {
        lastErrorMessage = nil
        switch result {
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled {
                lastErrorMessage = String(localized: "Sign in failed. Try again.")
                Log.identity.error("SIWA failed")
            }
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8),
                  let rawNonce = currentRawNonce
            else {
                lastErrorMessage = String(localized: "Sign in failed. Try again.")
                return
            }
            isWorking = true
            defer { isWorking = false }
            do {
                let newSession = try await client.signInWithApple(idToken: idToken, rawNonce: rawNonce)
                KeychainStore.setString(credential.user, for: KeychainStore.Keys.appleUserId)
                store(newSession)
                state = .signedIn(userId: newSession.userId)
                Log.identity.info("Signed in")
                onSignIn?()
            } catch AuthClientError.notConfigured {
                lastErrorMessage = String(localized: "Oko's server is not configured in this build.")
            } catch {
                lastErrorMessage = String(localized: "Sign in failed. Try again.")
                Log.identity.error("Proxy sign-in failed")
            }
        }
    }

    // MARK: Tokens

    /// A valid access token, refreshed first if it expires within 60 s.
    func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        guard let current = session else { throw RelayError.notSignedIn }
        if config.isUITestMode { return current.accessToken }
        if !forceRefresh, current.expiresAt.timeIntervalSinceNow > 60 {
            return current.accessToken
        }
        // Coalesce concurrent refreshes.
        if let refreshTask {
            return try await refreshTask.value.accessToken
        }
        let task = Task { [client] in try await client.refresh(refreshToken: current.refreshToken) }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let refreshed = try await task.value
            store(refreshed)
            return refreshed.accessToken
        } catch AuthClientError.http(let status, _) where (400..<500).contains(status) && status != 429 {
            // The refresh token is no longer valid: go back to the sign-in screen.
            Log.identity.error("Refresh rejected (\(status, privacy: .public))")
            signOut(wipe: false)
            throw RelayError.notSignedIn
        }
    }

    private func store(_ newSession: AuthSession) {
        session = newSession
        if let data = try? JSONEncoder().encode(newSession) {
            KeychainStore.set(data, for: KeychainStore.Keys.authSession)
        }
    }

    // MARK: Credential state

    /// Checks the Apple credential on launch and on `credentialRevokedNotification`.
    func checkAppleCredentialState() async {
        guard isSignedIn, !config.isUITestMode,
              let appleUserId = KeychainStore.string(for: KeychainStore.Keys.appleUserId)
        else { return }
        // A failed check says nothing about the credential: keep the session.
        guard let state = await Self.credentialState(forUserID: appleUserId) else {
            Log.identity.error("Apple credential state check failed")
            return
        }
        if Self.signsOut(state) {
            Log.identity.info("Apple credential revoked")
            signOut(wipe: true)
        }
    }

    /// Whether a credential state means the user must sign in again. The simulator can report
    /// `.notFound` for a credential that is still valid, which signed users out (and wiped their
    /// settings) on every relaunch, so there only `.revoked` counts.
    private static func signsOut(_ state: ASAuthorizationAppleIDProvider.CredentialState) -> Bool {
        #if targetEnvironment(simulator)
        state == .revoked
        #else
        state == .revoked || state == .notFound
        #endif
    }

    /// `nil` when the check itself failed. The state passed with an error is meaningless (it reads
    /// as `.revoked`, raw value 0); the simulator fails this way with AKAuthenticationError -7084.
    /// Nonisolated so the handler isn't `@MainActor`; AuthenticationServices calls it on a background queue.
    nonisolated private static func credentialState(forUserID userID: String) async -> ASAuthorizationAppleIDProvider.CredentialState? {
        await withCheckedContinuation { continuation in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: userID) { state, error in
                continuation.resume(returning: error == nil ? state : nil)
            }
        }
    }

    // MARK: Sign out / delete

    /// Local sign-out. `wipe` also erases settings and shortcut mappings.
    func signOut(wipe: Bool) {
        if let refreshToken = session?.refreshToken, !config.isUITestMode {
            let client = client
            Task { await client.signOut(refreshToken: refreshToken) }
        }
        session = nil
        KeychainStore.delete(KeychainStore.Keys.authSession)
        KeychainStore.delete(KeychainStore.Keys.appleUserId)
        KeychainStore.deleteAll(prefix: KeychainStore.Keys.attestKeyPrefix)
        state = .signedOut
        onSignOut?(wipe)
    }

    /// A fresh Sign in with Apple authorization for account deletion. Returns the authorization code.
    func reauthorizeForDeletion() async throws -> String {
        let coordinator = AppleReauthorizationCoordinator()
        reauthCoordinator = coordinator
        defer { reauthCoordinator = nil }
        let request = ASAuthorizationAppleIDProvider().createRequest()
        prepare(request)
        let authorization = try await coordinator.perform(request)
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let codeData = credential.authorizationCode,
              let code = String(data: codeData, encoding: .utf8)
        else { throw RelayError.invalidResponse }
        return code
    }

    // MARK: Nonce

    static func makeRawNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension AuthService: AccessTokenProviding {
    nonisolated func accessToken(forceRefresh: Bool) async throws -> String {
        try await validAccessToken(forceRefresh: forceRefresh)
    }
}

/// Runs a programmatic `ASAuthorizationController` request and returns the result.
final class AppleReauthorizationCoordinator: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorization, Error>?

    func perform(_ request: ASAuthorizationAppleIDRequest) async throws -> ASAuthorization {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            controller.performRequests()
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        continuation?.resume(returning: authorization)
        continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let window = scenes.compactMap(\.keyWindow).first { return window }
        guard let scene = scenes.first else { preconditionFailure("No window scene for Sign in with Apple") }
        return ASPresentationAnchor(windowScene: scene)
    }
}
