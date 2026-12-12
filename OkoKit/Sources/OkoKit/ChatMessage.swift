import Foundation

/// The role of a message in the Anthropic Messages API.
public enum ChatRole: String, Codable, Sendable, Hashable {
    case user
    case assistant
}

/// A `tool_result` block. `content` is the JSON string produced by the executor.
public struct ToolResultBlock: Sendable, Hashable, Codable {
    public var toolUseId: String
    public var contentJSON: String
    public var isError: Bool

    public init(toolUseId: String, contentJSON: String, isError: Bool) {
        self.toolUseId = toolUseId
        self.contentJSON = contentJSON
        self.isError = isError
    }
}

/// A `tool_use` block as produced by the model.
public struct ToolUseBlock: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    public var input: JSONValue

    public init(id: String, name: String, input: JSONValue) {
        self.id = id
        self.name = name
        self.input = input
    }
}

/// A `thinking` block as produced by the model. It goes back to the API unchanged.
public struct ThinkingBlock: Sendable, Hashable, Codable {
    public var thinking: String
    public var signature: String

    public init(thinking: String, signature: String) {
        self.thinking = thinking
        self.signature = signature
    }
}

/// A content block of a chat message, encoded exactly as the Anthropic Messages API expects.
public enum ContentBlock: Sendable, Hashable {
    case text(String)
    case toolUse(ToolUseBlock)
    case toolResult(ToolResultBlock)
    case thinking(ThinkingBlock)
    case redactedThinking(data: String)

    public var isThinking: Bool {
        switch self {
        case .thinking, .redactedThinking: true
        default: false
        }
    }

    public var isText: Bool {
        if case .text = self { return true }
        return false
    }

    public var toolUse: ToolUseBlock? {
        if case .toolUse(let block) = self { return block }
        return nil
    }

    public var toolResult: ToolResultBlock? {
        if case .toolResult(let block) = self { return block }
        return nil
    }
}

extension ContentBlock: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, text, id, name, input
        case toolUseId = "tool_use_id"
        case content
        case isError = "is_error"
        case thinking, signature, data
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "text":
            self = .text(try container.decode(String.self, forKey: .text))
        case "tool_use":
            self = .toolUse(ToolUseBlock(
                id: try container.decode(String.self, forKey: .id),
                name: try container.decode(String.self, forKey: .name),
                input: try container.decodeIfPresent(JSONValue.self, forKey: .input) ?? .object([:])
            ))
        case "tool_result":
            self = .toolResult(ToolResultBlock(
                toolUseId: try container.decode(String.self, forKey: .toolUseId),
                contentJSON: try container.decode(String.self, forKey: .content),
                isError: try container.decodeIfPresent(Bool.self, forKey: .isError) ?? false
            ))
        case "thinking":
            self = .thinking(ThinkingBlock(
                thinking: try container.decode(String.self, forKey: .thinking),
                signature: try container.decode(String.self, forKey: .signature)
            ))
        case "redacted_thinking":
            self = .redactedThinking(data: try container.decode(String.self, forKey: .data))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown block type \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try container.encode("text", forKey: .type)
            try container.encode(text, forKey: .text)
        case .toolUse(let block):
            try container.encode("tool_use", forKey: .type)
            try container.encode(block.id, forKey: .id)
            try container.encode(block.name, forKey: .name)
            // The Messages API requires `input` to be an object.
            if case .object = block.input {
                try container.encode(block.input, forKey: .input)
            } else {
                try container.encode(JSONValue.object([:]), forKey: .input)
            }
        case .toolResult(let block):
            try container.encode("tool_result", forKey: .type)
            try container.encode(block.toolUseId, forKey: .toolUseId)
            try container.encode(block.contentJSON, forKey: .content)
            if block.isError {
                try container.encode(true, forKey: .isError)
            }
        case .thinking(let block):
            try container.encode("thinking", forKey: .type)
            try container.encode(block.thinking, forKey: .thinking)
            try container.encode(block.signature, forKey: .signature)
        case .redactedThinking(let data):
            try container.encode("redacted_thinking", forKey: .type)
            try container.encode(data, forKey: .data)
        }
    }
}

/// One message of the in-memory conversation.
public struct ChatMessage: Sendable, Hashable, Codable {
    public var role: ChatRole
    public var content: [ContentBlock]

    public init(role: ChatRole, content: [ContentBlock]) {
        self.role = role
        self.content = content
    }

    /// True for a user message that starts a turn (it carries at least one text block).
    public var startsTurn: Bool {
        role == .user && content.contains(where: \.isText)
    }
}

/// One shortcut the model may run. The proxy lists it in the system prompt (names are never sent).
public struct ChatShortcut: Sendable, Hashable, Codable {
    public var handle: String
    public var instruction: String
    public var inputDescription: String?
    /// The model writes this shortcut's input in the user's writing style. Sent only as `true`,
    /// and only for a shortcut with input while there are writing samples, so older proxies keep
    /// accepting the body for everyone else.
    public var useWritingStyle: Bool

    public init(handle: String, instruction: String, inputDescription: String?, useWritingStyle: Bool = false) {
        self.handle = handle
        self.instruction = instruction
        self.inputDescription = inputDescription
        self.useWritingStyle = useWritingStyle
    }

    private enum CodingKeys: String, CodingKey {
        case handle, instruction
        case inputDescription = "input_description"
        case useWritingStyle = "use_writing_style"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        handle = try container.decode(String.self, forKey: .handle)
        instruction = try container.decode(String.self, forKey: .instruction)
        inputDescription = try container.decodeIfPresent(String.self, forKey: .inputDescription)
        useWritingStyle = try container.decodeIfPresent(Bool.self, forKey: .useWritingStyle) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(handle, forKey: .handle)
        try container.encode(instruction, forKey: .instruction)
        try container.encodeIfPresent(inputDescription, forKey: .inputDescription)
        if useWritingStyle { try container.encode(true, forKey: .useWritingStyle) }
    }
}

/// Samples of how the user writes. The proxy asks the model to write message text (and the input
/// of shortcuts marked `useWritingStyle`) in the same style.
public enum WritingStyle {
    public static let maxSamples = 4
    public static let maxSampleLength = 200

    /// The samples as sent: trimmed, blanks dropped, at most `maxSamples` of at most
    /// `maxSampleLength` characters each.
    public static func normalized(_ samples: [String]) -> [String] {
        samples
            .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxSampleLength)) }
            .filter { !$0.isEmpty }
            .prefix(maxSamples)
            .map { $0 }
    }
}

/// The per-call facts the proxy writes into its system prompt.
public struct ChatContext: Sendable, Hashable, Codable {
    /// `pl` or `en`.
    public var language: String
    /// Local wall-clock time, `YYYY-MM-DDTHH:mm`, without a time zone.
    public var localTime: String
    /// The session's voice preset; the proxy looks up its grammatical gender.
    public var voice: String
    public var shortcuts: [ChatShortcut]
    /// The default music app (`spotify`), sent only when it isn't Apple Music, so proxies older
    /// than app 1.1 keep accepting the body for everyone else.
    public var musicProvider: String?
    /// Samples of how the user writes (`WritingStyle`), sent only when there are some.
    public var writingSamples: [String]?

    public init(language: String, localTime: String, voice: String, shortcuts: [ChatShortcut], musicProvider: String? = nil, writingSamples: [String]? = nil) {
        self.language = language
        self.localTime = localTime
        self.voice = voice
        self.shortcuts = shortcuts
        self.musicProvider = musicProvider
        self.writingSamples = writingSamples
    }

    private enum CodingKeys: String, CodingKey {
        case language, voice, shortcuts
        case localTime = "local_time"
        case musicProvider = "music_provider"
        case writingSamples = "writing_samples"
    }
}

/// The body of `POST /v1/chat` (contract version 3). `tools` and `messages` use the Messages API
/// shapes; the proxy adds the system prompt (built from `context`), the model and the settings.
public struct ChatRequestBody: Sendable, Hashable, Codable {
    public static let contractVersion = 3

    public var contractVersion: Int = ChatRequestBody.contractVersion
    public var context: ChatContext
    public var tools: [JSONValue]
    public var messages: [ChatMessage]

    public init(context: ChatContext, tools: [JSONValue], messages: [ChatMessage]) {
        self.context = context
        self.tools = tools
        self.messages = messages
    }

    private enum CodingKeys: String, CodingKey {
        case contractVersion = "contract_version"
        case context, tools, messages
    }

    /// Encodes the exact bytes that are both sent and hashed for the App Attest assertion.
    /// Keys are sorted so the tool definitions stay byte-identical across calls (prompt caching).
    public func encodedBody() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return try encoder.encode(self)
    }
}
