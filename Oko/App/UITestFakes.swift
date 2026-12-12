#if DEBUG
import Foundation
import OkoKit

// Debug-only fakes behind `-OkoUITestMode`. They let the app run end to end in the
// simulator without the proxy, App Attest, or a microphone.

/// Replays scripted Anthropic events.
nonisolated final class FakeChatClient: ChatStreaming {
    static let demoCatalog = VoiceCatalog(
        defaults: ["pl": "kasia", "en": "roger"],
        voices: [
            .init(id: "kasia", displayName: "Kasia", languages: ["pl"], sampleURLs: [:]),
            .init(id: "konrad", displayName: "Konrad", languages: ["pl"], sampleURLs: [:]),
            .init(id: "norwid", displayName: "Norwid", languages: ["pl", "en"], sampleURLs: [:]),
            .init(id: "monika", displayName: "Monika", languages: ["pl"], sampleURLs: [:]),
            .init(id: "aleksander", displayName: "Aleksander", languages: ["pl", "en"], sampleURLs: [:]),
            .init(id: "marek", displayName: "Marek", languages: ["pl"], sampleURLs: [:]),
            .init(id: "jakub", displayName: "Jakub", languages: ["pl"], sampleURLs: [:]),
            .init(id: "roger", displayName: "Roger", languages: ["en"], sampleURLs: [:]),
            .init(id: "charlie", displayName: "Charlie", languages: ["en"], sampleURLs: [:]),
        ]
    )

    func stream(_ body: ChatRequestBody, onHeaders: @escaping @Sendable () -> Void) -> AsyncThrowingStream<AnthropicStreamEvent, Error> {
        let script = Self.script(for: body)
        return AsyncThrowingStream { continuation in
            let task = Task {
                try? await Task.sleep(for: .milliseconds(400))
                onHeaders()
                var parser = AnthropicSSEParser()
                for line in SSELineSplitter.lines(of: script) {
                    for event in parser.feed(line: line) {
                        continuation.yield(event)
                        switch event {
                        case .textDelta, .thinkingDelta: try? await Task.sleep(for: .milliseconds(60))
                        default: break
                        }
                    }
                }
                for event in parser.finish() { continuation.yield(event) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func script(for body: ChatRequestBody) -> String {
        let last = body.messages.last
        let lastText = last?.content.compactMap { block -> String? in
            if case .text(let text) = block { return text }
            return nil
        }.last?.lowercased() ?? ""
        if last?.content.contains(where: { $0.toolResult != nil }) == true, lastText.isEmpty {
            return textReply("Done.")
        }
        // Spotify tools only while the app sends them (integration on and its requirements met).
        let sentTools = Set(body.tools.compactMap { $0["name"]?.stringValue })
        if lastText.contains("spotify"), sentTools.contains("spotify_search") {
            if lastText.contains("liked") || lastText.contains("polubion") {
                return toolReply(name: "spotify_liked_songs", json: "{}")
            }
            return toolReply(name: "spotify_search", json: #"{"query":"Kult"}"#)
        }
        if lastText.contains("timer") || lastText.contains("minut") {
            let seconds = lastText.contains("ten") || lastText.contains("10") || lastText.contains("dziesięć") ? 600 : 300
            return toolReply(name: "set_timer", json: #"{"duration_seconds":\#(seconds)}"#)
        }
        return textReply("This is a demo reply from Oko. The server is not connected in this mode.")
    }

    private static func event(_ name: String, _ json: String) -> String {
        "event: \(name)\ndata: \(json)\n\n"
    }

    /// A thinking block at index 0; the reply follows at index 1.
    private static func thinkingOpening() -> String {
        var script = event("message_start", #"{"type":"message_start","message":{"id":"demo"}}"#)
        script += event("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#)
        for word in "The user wants a quick answer, so one short sentence is enough.".split(separator: " ") {
            script += event("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"\#(word) "}}"#)
        }
        script += event("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"demo"}}"#)
        script += event("content_block_stop", #"{"type":"content_block_stop","index":0}"#)
        return script
    }

    private static func textReply(_ text: String) -> String {
        var script = thinkingOpening()
        script += event("content_block_start", #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#)
        for word in text.split(separator: " ", omittingEmptySubsequences: false) {
            let escaped = String(data: try! JSONEncoder().encode(String(word) + " "), encoding: .utf8)!
            script += event("content_block_delta", #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":\#(escaped)}}"#)
        }
        script += event("content_block_stop", #"{"type":"content_block_stop","index":1}"#)
        script += event("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#)
        script += event("message_stop", #"{"type":"message_stop"}"#)
        return script
    }

    private static func toolReply(name: String, json: String) -> String {
        let escaped = String(data: try! JSONEncoder().encode(json), encoding: .utf8)!
        var script = thinkingOpening()
        script += event("content_block_start", #"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_demo_\#(UUID().uuidString.prefix(8))","name":"\#(name)","input":{}}}"#)
        script += event("content_block_delta", #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":\#(escaped)}}"#)
        script += event("content_block_stop", #"{"type":"content_block_stop","index":1}"#)
        script += event("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#)
        script += event("message_stop", #"{"type":"message_stop"}"#)
        return script
    }
}

/// Returns a fixed transcript (`-OkoUITestTranscript "<text>"`, default "set a timer for five minutes").
final class FakeSpeechInput: SpeechInputting {
    private var continuation: AsyncStream<SpeechInputEvent>.Continuation?
    private var task: Task<Void, Never>?

    /// Also replaces typed prompts in demo mode, so the fake chat always gets the text it expects.
    static var transcript: String {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-OkoUITestTranscript"), index + 1 < arguments.count {
            return arguments[index + 1]
        }
        return "set a timer for five minutes"
    }

    func start(language: AssistantLanguage, hints: [String], audio: SessionAudio) async throws -> AsyncStream<SpeechInputEvent> {
        let (stream, continuation) = AsyncStream<SpeechInputEvent>.makeStream()
        self.continuation = continuation
        let words = Self.transcript.split(separator: " ")
        task = Task {
            for count in 1...max(words.count, 1) {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                continuation.yield(.volatile(words.prefix(count).joined(separator: " ")))
            }
        }
        return stream
    }

    func applyHints(_ hints: [String]) async {}

    func stopCapture() {}

    func finish() async -> String {
        task?.cancel()
        continuation?.finish()
        return Self.transcript
    }

    func cancel() {
        task?.cancel()
        continuation?.finish()
    }
}

/// A TTS connector whose sockets fail immediately (spoken replies are off in UI test mode).
nonisolated final class FakeTTSConnector: TTSConnecting {
    func makeConnection(voice: String, language: String) -> any TTSConnectionProtocol { FailingTTSConnection() }
}

nonisolated final class FailingTTSConnection: TTSConnectionProtocol, @unchecked Sendable {
    let events: AsyncStream<TTSEvent>
    private let continuation: AsyncStream<TTSEvent>.Continuation

    init() {
        (events, continuation) = AsyncStream<TTSEvent>.makeStream()
    }

    func connect() async {
        continuation.yield(.failed(.upgradeFailed(status: nil)))
        continuation.finish()
    }

    func send(phrase: String) {}
    func endInput() {}
    func close() { continuation.finish() }
}
#endif
