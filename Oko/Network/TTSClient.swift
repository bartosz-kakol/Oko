import Foundation
import OkoKit
import Synchronization

nonisolated enum TTSFailure: Sendable, Equatable {
    case upgradeFailed(status: Int?)
    case openTimeout
    case okoError(String)
    case abnormalClose
}

nonisolated enum TTSEvent: Sendable {
    case opened
    /// 16-bit little-endian PCM, mono, 24 kHz, plus the number of characters it voices.
    case audio(Data, alignedChars: Int)
    case final
    case failed(TTSFailure)
    case closed
}

/// Opens TTS sockets. Abstracted so the UI test mode can run without the relay.
nonisolated protocol TTSConnecting: Sendable {
    func makeConnection(voice: String, language: String) -> any TTSConnectionProtocol
}

nonisolated protocol TTSConnectionProtocol: AnyObject, Sendable {
    var events: AsyncStream<TTSEvent> { get }
    func connect() async
    func send(phrase: String)
    func endInput()
    func close()
}

nonisolated final class RelayTTSConnector: TTSConnecting {
    private let relay: RelayClient
    private let assertions: any AssertionProviding

    init(relay: RelayClient, assertions: any AssertionProviding) {
        self.relay = relay
        self.assertions = assertions
    }

    func makeConnection(voice: String, language: String) -> any TTSConnectionProtocol {
        TTSConnection(relay: relay, assertions: assertions, voice: voice, language: language)
    }
}

/// One `wss://…/v1/tts?voice=<id>&language=<code>` socket for one model call.
nonisolated final class TTSConnection: NSObject, URLSessionWebSocketDelegate, TTSConnectionProtocol, @unchecked Sendable {
    static let openTimeout: Duration = .seconds(3)

    private struct State {
        var task: URLSessionWebSocketTask?
        var session: URLSession?
        var opened = false
        var finished = false
        var pending: [String] = []
    }

    let events: AsyncStream<TTSEvent>
    private let continuation: AsyncStream<TTSEvent>.Continuation
    private let relay: RelayClient
    private let assertions: any AssertionProviding
    private let voice: String
    private let language: String
    private let state = Mutex(State())

    init(relay: RelayClient, assertions: any AssertionProviding, voice: String, language: String) {
        self.relay = relay
        self.assertions = assertions
        self.voice = voice
        self.language = language
        (events, continuation) = AsyncStream<TTSEvent>.makeStream()
        super.init()
    }

    func connect() async {
        do {
            var request = try await relay.makeRequest(path: "tts", query: [URLQueryItem(name: "voice", value: voice), URLQueryItem(name: "language", value: language)], method: "GET", body: nil, authenticated: true)
            for (name, value) in try await assertions.assertionHeaders(target: AssertionCanonical.ttsTarget(voice: voice, language: language), body: Data()) {
                request.setValue(value, forHTTPHeaderField: name)
            }
            if var components = request.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) {
                components.scheme = components.scheme == "http" ? "ws" : "wss"
                request.url = components.url
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            let task = session.webSocketTask(with: request)
            let shouldStart = state.withLock { state -> Bool in
                guard !state.finished else { return false }
                state.task = task
                state.session = session
                return true
            }
            guard shouldStart else {
                session.invalidateAndCancel()
                return
            }
            task.resume()
            Task { [weak self] in
                try? await Task.sleep(for: Self.openTimeout)
                self?.failIfNotOpened()
            }
        } catch {
            fail(.upgradeFailed(status: nil))
        }
    }

    func send(phrase: String) {
        let message = Self.encode(text: phrase + " ")
        let task: URLSessionWebSocketTask? = state.withLock { state in
            guard !state.finished else { return nil }
            if state.opened { return state.task }
            state.pending.append(message)
            return nil
        }
        task?.send(.string(message)) { _ in }
    }

    /// `{"text": ""}` = end of input. ElevenLabs then finishes and the relay closes with 1000.
    func endInput() {
        let message = Self.encode(text: "")
        let task: URLSessionWebSocketTask? = state.withLock { state in
            guard !state.finished else { return nil }
            if state.opened { return state.task }
            state.pending.append(message)
            return nil
        }
        task?.send(.string(message)) { _ in }
    }

    func close() {
        let (task, session) = state.withLock { state -> (URLSessionWebSocketTask?, URLSession?) in
            guard !state.finished else { return (nil, nil) }
            state.finished = true
            return (state.task, state.session)
        }
        task?.cancel(with: .normalClosure, reason: nil)
        session?.finishTasksAndInvalidate()
        continuation.finish()
    }

    private static func encode(text: String) -> String {
        let data = (try? JSONEncoder().encode(["text": text])) ?? Data(#"{"text":""}"#.utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private func failIfNotOpened() {
        let shouldFail = state.withLock { !$0.opened && !$0.finished }
        if shouldFail { fail(.openTimeout) }
    }

    private func fail(_ failure: TTSFailure) {
        let (task, session, alreadyFinished) = state.withLock { state -> (URLSessionWebSocketTask?, URLSession?, Bool) in
            let was = state.finished
            state.finished = true
            return (state.task, state.session, was)
        }
        guard !alreadyFinished else { return }
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
        continuation.yield(.failed(failure))
        continuation.finish()
    }

    private func finishNormally() {
        let (session, alreadyFinished) = state.withLock { state -> (URLSession?, Bool) in
            let was = state.finished
            state.finished = true
            return (state.session, was)
        }
        guard !alreadyFinished else { return }
        session?.finishTasksAndInvalidate()
        continuation.yield(.closed)
        continuation.finish()
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) {
        Task { [weak self] in
            while true {
                let message: URLSessionWebSocketTask.Message
                do {
                    message = try await task.receive()
                } catch {
                    // Completion is reported through the delegate.
                    return
                }
                guard let self else { return }
                let text: String
                switch message {
                case .string(let string): text = string
                case .data(let data): text = String(decoding: data, as: UTF8.self)
                @unknown default: continue
                }
                self.handle(frame: text)
            }
        }
    }

    private func handle(frame: String) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(frame.utf8))) as? [String: Any] else { return }
        if let error = object["oko_error"] as? String {
            fail(.okoError(error))
            return
        }
        if let base64 = object["audio"] as? String, !base64.isEmpty, let pcm = Data(base64Encoded: base64) {
            var chars = 0
            if let alignment = object["normalizedAlignment"] as? [String: Any], let list = alignment["chars"] as? [Any] {
                chars = list.count
            } else if let alignment = object["alignment"] as? [String: Any], let list = alignment["chars"] as? [Any] {
                chars = list.count
            }
            continuation.yield(.audio(pcm, alignedChars: chars))
        }
        if (object["isFinal"] as? Bool) == true {
            continuation.yield(.final)
        }
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        let pending = state.withLock { state -> [String] in
            guard !state.finished else { return [] }
            state.opened = true
            defer { state.pending = [] }
            return state.pending
        }
        continuation.yield(.opened)
        for message in pending {
            webSocketTask.send(.string(message)) { _ in }
        }
        receiveLoop(webSocketTask)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        if closeCode == .normalClosure {
            finishNormally()
        } else {
            fail(.abnormalClose)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let opened = state.withLock { $0.opened }
        if !opened {
            fail(.upgradeFailed(status: (task.response as? HTTPURLResponse)?.statusCode))
        } else if error != nil {
            fail(.abnormalClose)
        } else {
            finishNormally()
        }
    }
}
