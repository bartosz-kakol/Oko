import os
import Foundation
import OkoKit
import Synchronization

/// Streams one `/chat` model call as parsed Anthropic events.
nonisolated protocol ChatStreaming: Sendable {
    /// `onHeaders` fires once HTTP 200 headers arrive (the TTS socket opens only then).
    func stream(_ body: ChatRequestBody, onHeaders: @escaping @Sendable () -> Void) -> AsyncThrowingStream<AnthropicStreamEvent, Error>
}

/// Builds App Attest assertion headers for a canonical target and body.
nonisolated protocol AssertionProviding: Sendable {
    func assertionHeaders(target: String, body: Data) async throws -> [String: String]
    /// Drops the stored key and re-attests (after `401 attestation_required`).
    func reattest() async throws
}

/// The real `/chat` client: JWT + assertion headers, SSE parsing off the main actor,
/// header / first-event / gap timeouts, and one retry each for an expired token, a lost
/// attestation and a rejected assertion.
nonisolated final class RelayChatClient: ChatStreaming {
    static let headersTimeout: Duration = .seconds(10)
    static let firstEventTimeout: Duration = .seconds(15)
    static let eventGapTimeout: Duration = .seconds(20)

    private let relay: RelayClient
    private let assertions: any AssertionProviding

    init(relay: RelayClient, assertions: any AssertionProviding) {
        self.relay = relay
        self.assertions = assertions
    }

    func stream(_ body: ChatRequestBody, onHeaders: @escaping @Sendable () -> Void) -> AsyncThrowingStream<AnthropicStreamEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream<AnthropicStreamEvent, Error>.makeStream()
        let task = Task.detached { [relay, assertions] in
            do {
                let bytes = try await Self.open(body: body, relay: relay, assertions: assertions)
                onHeaders()
                try await Self.pump(bytes: bytes, into: continuation)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error is CancellationError ? error : RelayError.from(error))
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Sends the request and returns the byte stream once a 200 arrives, applying the retry rules.
    private static func open(body: ChatRequestBody, relay: RelayClient, assertions: any AssertionProviding) async throws -> URLSession.AsyncBytes {
        let bodyData = try body.encodedBody()
        var refreshedToken = false
        var reattested = false
        var retriedAssertion = false

        while true {
            try Task.checkCancellation()
            var request = try await relay.makeRequest(path: "chat", method: "POST", body: bodyData, authenticated: true, forceRefresh: refreshedToken)
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            for (name, value) in try await assertions.assertionHeaders(target: AssertionCanonical.chatTarget, body: bodyData) {
                request.setValue(value, forHTTPHeaderField: name)
            }

            let finalRequest = request
            let (bytes, response) = try await withTimeout(headersTimeout) {
                try await relay.session.bytes(for: finalRequest)
            }
            guard let http = response as? HTTPURLResponse else { throw RelayError.invalidResponse }
            if http.statusCode == 200 { return bytes }

            var errorBody = Data()
            for try await byte in bytes {
                errorBody.append(byte)
                if errorBody.count > 64_000 { break }
            }
            let error = RelayClient.error(status: http.statusCode, data: errorBody)
            Log.network.info("chat status \(http.statusCode, privacy: .public)")
            switch error {
            case .relay(.unauthenticated, _) where !refreshedToken:
                refreshedToken = true
            case .relay(.attestationRequired, _) where !reattested:
                reattested = true
                try await assertions.reattest()
            case .relay(.assertionInvalid, _) where !retriedAssertion:
                retriedAssertion = true
            case .relay(.assertionInvalid, _):
                throw RelayError.relay(.internal, status: 401)
            default:
                throw error
            }
        }
    }

    /// Reads bytes → lines → events, enforcing the first-event and gap timeouts.
    private static func pump(bytes: URLSession.AsyncBytes, into continuation: AsyncThrowingStream<AnthropicStreamEvent, Error>.Continuation) async throws {
        let lastActivity = Mutex<(time: ContinuousClock.Instant, sawEvent: Bool)>((.now, false))
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var splitter = SSELineSplitter()
                var parser = AnthropicSSEParser()
                for try await byte in bytes {
                    guard let line = splitter.append(byte) else { continue }
                    let events = parser.feed(line: line)
                    if !events.isEmpty {
                        lastActivity.withLock { $0 = (.now, true) }
                        for event in events { continuation.yield(event) }
                    }
                }
                if let rest = splitter.flush() {
                    for event in parser.feed(line: rest) { continuation.yield(event) }
                }
                for event in parser.finish() { continuation.yield(event) }
            }
            group.addTask {
                while true {
                    try await Task.sleep(for: .milliseconds(500))
                    let (time, sawEvent) = lastActivity.withLock { $0 }
                    let limit = sawEvent ? eventGapTimeout : firstEventTimeout
                    if ContinuousClock.now - time > limit { throw RelayError.timeout }
                }
            }
            // The reader finishing (or either task throwing) ends the group.
            try await group.next()
            group.cancelAll()
        }
    }
}

/// Runs `operation`, throwing `RelayError.timeout` if it takes longer than `duration`.
nonisolated func withTimeout<T: Sendable>(_ duration: Duration, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: duration)
            throw RelayError.timeout
        }
        guard let result = try await group.next() else { throw RelayError.timeout }
        group.cancelAll()
        return result
    }
}
