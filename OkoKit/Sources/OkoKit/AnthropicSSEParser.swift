import Foundation

/// High-level events produced from Anthropic's streaming Messages API.
public enum AnthropicStreamEvent: Sendable, Equatable {
    case messageStart
    case textStart(index: Int)
    case textDelta(index: Int, text: String)
    case thinkingStart(index: Int)
    case thinkingDelta(index: Int, text: String)
    case thinkingEnd(index: Int)
    case toolUseStart(index: Int, id: String, name: String)
    /// Emitted at `content_block_stop` of a `tool_use` block, ready to execute.
    /// `inputValid` is false when the buffered JSON could not be parsed.
    case toolUseReady(index: Int, block: ToolUseBlock, inputValid: Bool)
    case messageDelta(stopReason: String?)
    /// The completed assistant message, all blocks in index order.
    case messageStop(message: ChatMessage, stopReason: String?)
    case error(type: String, message: String)
}

/// A line-oriented SSE parser specialised for Anthropic's event payloads.
///
/// Feed it one line at a time (without the trailing newline). An empty line dispatches the
/// pending event. Because some line splitters drop empty lines, a new `event:` line also
/// dispatches any pending data.
public struct AnthropicSSEParser: Sendable {
    private enum BlockState: Sendable {
        case text(String)
        case thinking(text: String, signature: String)
        case redactedThinking(data: String)
        case toolUse(id: String, name: String, json: String)
        case ignored
    }

    private var eventName: String?
    private var dataLines: [String] = []
    private var blocks: [Int: BlockState] = [:]
    private var completedTools: [Int: ToolUseBlock] = [:]
    private var stopReason: String?
    public private(set) var didStop = false

    public init() {}

    public mutating func feed(line rawLine: String) -> [AnthropicStreamEvent] {
        var line = rawLine
        if line.hasSuffix("\r") { line.removeLast() }

        if line.isEmpty {
            return dispatch()
        }
        if line.hasPrefix(":") {
            return []
        }
        var events: [AnthropicStreamEvent] = []
        if let value = Self.fieldValue(line, field: "event") {
            if !dataLines.isEmpty { events += dispatch() }
            eventName = value
        } else if let value = Self.fieldValue(line, field: "data") {
            dataLines.append(value)
        }
        return events
    }

    /// Dispatches anything still pending at the end of the stream.
    public mutating func finish() -> [AnthropicStreamEvent] {
        dispatch()
    }

    private static func fieldValue(_ line: String, field: String) -> String? {
        guard line.hasPrefix(field + ":") else { return nil }
        var value = line.dropFirst(field.count + 1)
        if value.hasPrefix(" ") { value = value.dropFirst() }
        return String(value)
    }

    private mutating func dispatch() -> [AnthropicStreamEvent] {
        defer {
            eventName = nil
            dataLines = []
        }
        guard !dataLines.isEmpty else { return [] }
        let data = dataLines.joined(separator: "\n")
        guard let payload = try? JSONValue.parse(data) else { return [] }
        let type = payload["type"]?.stringValue ?? eventName ?? ""
        return handle(type: type, payload: payload)
    }

    private static func intValue(_ value: JSONValue?) -> Int? {
        switch value {
        case .int(let int): return int
        case .double(let double): return Int(double)
        default: return nil
        }
    }

    private mutating func handle(type: String, payload: JSONValue) -> [AnthropicStreamEvent] {
        switch type {
        case "message_start":
            blocks = [:]
            completedTools = [:]
            stopReason = nil
            didStop = false
            return [.messageStart]

        case "content_block_start":
            guard let index = Self.intValue(payload["index"]), let block = payload["content_block"] else { return [] }
            switch block["type"]?.stringValue {
            case "text":
                let initial = block["text"]?.stringValue ?? ""
                blocks[index] = .text(initial)
                var events: [AnthropicStreamEvent] = [.textStart(index: index)]
                if !initial.isEmpty { events.append(.textDelta(index: index, text: initial)) }
                return events
            case "tool_use":
                let id = block["id"]?.stringValue ?? ""
                let name = block["name"]?.stringValue ?? ""
                blocks[index] = .toolUse(id: id, name: name, json: "")
                return [.toolUseStart(index: index, id: id, name: name)]
            case "thinking":
                let initial = block["thinking"]?.stringValue ?? ""
                blocks[index] = .thinking(text: initial, signature: block["signature"]?.stringValue ?? "")
                var events: [AnthropicStreamEvent] = [.thinkingStart(index: index)]
                if !initial.isEmpty { events.append(.thinkingDelta(index: index, text: initial)) }
                return events
            case "redacted_thinking":
                blocks[index] = .redactedThinking(data: block["data"]?.stringValue ?? "")
                return []
            default:
                blocks[index] = .ignored
                return []
            }

        case "content_block_delta":
            guard let index = Self.intValue(payload["index"]), let delta = payload["delta"] else { return [] }
            switch (delta["type"]?.stringValue, blocks[index]) {
            case ("text_delta", .text(let existing)):
                let text = delta["text"]?.stringValue ?? ""
                blocks[index] = .text(existing + text)
                return text.isEmpty ? [] : [.textDelta(index: index, text: text)]
            case ("thinking_delta", .thinking(let existing, let signature)):
                let text = delta["thinking"]?.stringValue ?? ""
                blocks[index] = .thinking(text: existing + text, signature: signature)
                return text.isEmpty ? [] : [.thinkingDelta(index: index, text: text)]
            case ("signature_delta", .thinking(let text, let signature)):
                blocks[index] = .thinking(text: text, signature: signature + (delta["signature"]?.stringValue ?? ""))
                return []
            case ("input_json_delta", .toolUse(let id, let name, let json)):
                blocks[index] = .toolUse(id: id, name: name, json: json + (delta["partial_json"]?.stringValue ?? ""))
                return []
            default:
                return []
            }

        case "content_block_stop":
            guard let index = Self.intValue(payload["index"]) else { return [] }
            if case .thinking = blocks[index] { return [.thinkingEnd(index: index)] }
            guard case .toolUse(let id, let name, let json) = blocks[index] else { return [] }
            let parsed = try? JSONValue.parse(json)
            let valid: Bool
            if case .object = parsed { valid = true } else { valid = false }
            let block = ToolUseBlock(id: id, name: name, input: valid ? (parsed ?? .object([:])) : .object([:]))
            completedTools[index] = block
            return [.toolUseReady(index: index, block: block, inputValid: valid)]

        case "message_delta":
            stopReason = payload["delta"]?["stop_reason"]?.stringValue ?? stopReason
            return [.messageDelta(stopReason: stopReason)]

        case "message_stop":
            didStop = true
            return [.messageStop(message: assembledMessage(), stopReason: stopReason)]

        case "error":
            let errorType = payload["error"]?["type"]?.stringValue ?? "api_error"
            let message = payload["error"]?["message"]?.stringValue ?? ""
            return [.error(type: errorType, message: message)]

        default:
            // `ping` and unknown events are ignored.
            return []
        }
    }

    /// The assistant message built from all blocks received so far, in index order.
    /// Only completed tool calls are included (used for truncation on interruption).
    public func assembledMessage() -> ChatMessage {
        var content: [ContentBlock] = []
        for index in blocks.keys.sorted() {
            switch blocks[index] {
            case .text(let text):
                if !text.isEmpty { content.append(.text(text)) }
            case .thinking(let text, let signature):
                // Kept even with empty text: the signature is what the API checks.
                content.append(.thinking(ThinkingBlock(thinking: text, signature: signature)))
            case .redactedThinking(let data):
                content.append(.redactedThinking(data: data))
            case .toolUse:
                if let block = completedTools[index] { content.append(.toolUse(block)) }
            case .ignored, .none:
                break
            }
        }
        return ChatMessage(role: .assistant, content: content)
    }
}

/// Splits a byte stream into lines, keeping empty lines (unlike `AsyncBytes.lines`),
/// so SSE event boundaries are preserved. `\r\n` and `\n` are both accepted.
public struct SSELineSplitter: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    /// Appends one byte. Returns a completed line when a newline is seen.
    public mutating func append(_ byte: UInt8) -> String? {
        if byte == 0x0A {
            if buffer.last == 0x0D { buffer.removeLast() }
            let line = String(decoding: buffer, as: UTF8.self)
            buffer.removeAll(keepingCapacity: true)
            return line
        }
        buffer.append(byte)
        return nil
    }

    /// Returns the trailing partial line, if any.
    public mutating func flush() -> String? {
        guard !buffer.isEmpty else { return nil }
        if buffer.last == 0x0D { buffer.removeLast() }
        let line = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll()
        return line
    }

    /// Convenience for tests and fixtures: splits a whole text into lines.
    public static func lines(of text: String) -> [String] {
        var splitter = SSELineSplitter()
        var lines: [String] = []
        for byte in text.utf8 {
            if let line = splitter.append(byte) { lines.append(line) }
        }
        if let rest = splitter.flush() { lines.append(rest) }
        return lines
    }
}
