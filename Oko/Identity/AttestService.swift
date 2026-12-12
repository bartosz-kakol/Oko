import os
import CryptoKit
import DeviceCheck
import Foundation
import OkoKit

/// App Attest key management and per-request assertions.
///
/// All assertion generation goes through this actor and is strictly sequential, so the server
/// always sees increasing counters.
actor AttestService: AssertionProviding {
    enum Mode: Sendable, Equatable {
        case appAttest
        /// Simulator against a local proxy (Debug only).
        case devBypass(token: String)
        case unsupported
        /// `-OkoUITestMode`: no headers at all.
        case fake
    }

    nonisolated let mode: Mode
    private let relay: RelayClient
    private let currentUserId: @Sendable () async -> String?
    /// Serializes operations: each new operation awaits the previous one.
    private var tail: Task<Void, Never>?

    init(config: AppConfig, relay: RelayClient, currentUserId: @escaping @Sendable () async -> String?) {
        self.relay = relay
        self.currentUserId = currentUserId
        if config.isUITestMode {
            mode = .fake
        } else if DCAppAttestService.shared.isSupported {
            mode = .appAttest
        } else if let token = config.devAttestBypassToken {
            mode = .devBypass(token: token)
        } else {
            mode = .unsupported
        }
    }

    nonisolated var isUsable: Bool { mode != .unsupported }

    // MARK: Serialization

    private func serialized<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task<T, Error> {
            await previous?.value
            return try await operation()
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    // MARK: Key management

    /// Makes sure an attested key exists for the signed-in user. Runs eagerly after sign-in.
    @discardableResult
    func ensureAttestedKey() async throws -> String? {
        try await serialized { [self] in try await self.ensureKeyUnserialized() }
    }

    func reattest() async throws {
        try await serialized { [self] in
            if let userId = await self.currentUserId() {
                KeychainStore.delete(KeychainStore.Keys.attestKeyId(userId: userId))
            }
            _ = try await self.ensureKeyUnserialized()
        }
    }

    private func ensureKeyUnserialized() async throws -> String? {
        switch mode {
        case .fake, .devBypass: return nil
        case .unsupported: throw RelayError.attestationUnsupported
        case .appAttest: break
        }
        guard let userId = await currentUserId() else { throw RelayError.notSignedIn }
        let keychainKey = KeychainStore.Keys.attestKeyId(userId: userId)
        if let existing = KeychainStore.string(for: keychainKey) { return existing }

        var restartedAfterInvalidKey = false
        while true {
            do {
                let keyId = try await Self.withServerRetry { try await DCAppAttestService.shared.generateKey() }
                let challenge = try await relay.attestChallenge()
                let clientDataHash = Data(SHA256.hash(data: challenge))
                let attestation = try await Self.withServerRetry {
                    try await DCAppAttestService.shared.attestKey(keyId, clientDataHash: clientDataHash)
                }
                try await relay.attestRegister(keyId: keyId, attestation: attestation, challenge: challenge)
                KeychainStore.setString(keyId, for: keychainKey)
                Log.identity.info("App Attest key registered")
                return keyId
            } catch let error as DCError where (error.code == .invalidKey || error.code == .invalidInput) && !restartedAfterInvalidKey {
                restartedAfterInvalidKey = true
                KeychainStore.delete(keychainKey)
            }
        }
    }

    /// Retries `DCError.serverUnavailable` up to 3× with 1 s, 3 s, 9 s backoff.
    private static func withServerRetry<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        var delays: [Duration] = [.seconds(1), .seconds(3), .seconds(9)]
        while true {
            do {
                return try await operation()
            } catch let error as DCError where error.code == .serverUnavailable && !delays.isEmpty {
                try await Task.sleep(for: delays.removeFirst())
            }
        }
    }

    // MARK: Assertions

    func assertionHeaders(target: String, body: Data) async throws -> [String: String] {
        switch mode {
        case .fake:
            return [:]
        case .devBypass(let token):
            return ["X-Oko-Dev-Bypass": token]
        case .unsupported:
            throw RelayError.attestationUnsupported
        case .appAttest:
            return try await serialized { [self] in
                guard let keyId = try await self.ensureKeyUnserialized() else { return [:] }
                let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
                let hash = AssertionCanonical.clientDataHash(target: target, body: body, timestampMs: timestamp)
                do {
                    let assertion = try await DCAppAttestService.shared.generateAssertion(keyId, clientDataHash: hash)
                    return [
                        "X-Oko-Key-Id": keyId,
                        "X-Oko-Assertion": assertion.base64EncodedString(),
                        "X-Oko-Timestamp": String(timestamp),
                    ]
                } catch let error as DCError where error.code == .invalidKey {
                    // The key is gone (e.g. restored backup); re-attest on the next request.
                    if let userId = await self.currentUserId() {
                        KeychainStore.delete(KeychainStore.Keys.attestKeyId(userId: userId))
                    }
                    throw error
                }
            }
        }
    }
}
