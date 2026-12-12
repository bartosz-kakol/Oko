import Foundation

/// The in-memory conversation of one session. Never persisted.
public struct Conversation: Sendable {
    /// Messages beyond this count are trimmed (whole turns, oldest first) when a turn starts.
    public static let historyLimit = 40
    /// The proxy rejects messages with more blocks than this.
    public static let maxBlocksPerMessage = 20

    public private(set) var messages: [ChatMessage] = []
    /// Results that were handled locally and not yet sent to the model, in tool_use order.
    public var pendingToolResults: [ToolResultBlock] = []
    /// Text notes (e.g. Undo notes) prepended to the next user message.
    public var pendingNotes: [String] = []

    public init() {}

    public var isEmpty: Bool { messages.isEmpty }

    /// Adds the user's final transcript.
    ///
    /// Pending tool results come first, then notes, then the text. If the last message is
    /// already a user message (a failed or interrupted turn), the new text is merged into it as
    /// an additional text block so roles keep alternating.
    ///
    /// A new turn also removes all earlier thinking blocks and trims the history. A block is valid
    /// only while the system prompt and everything before it stay byte-identical, and the system
    /// prompt carries the local time, so older blocks would be rejected with a 400. Nothing changes
    /// the prefix after this point until the next turn.
    public mutating func appendUserUtterance(_ text: String) {
        defer { trim() }
        for index in messages.indices { messages[index].content.removeAll(where: \.isThinking) }
        let notes = pendingNotes.map(ContentBlock.text)
        pendingNotes = []
        if let last = messages.last, last.role == .user {
            var merged = last
            merged.content += pendingToolResults.map(ContentBlock.toolResult) + notes + [.text(text)]
            pendingToolResults = []
            merged.content = Self.capBlocks(merged.content)
            messages[messages.count - 1] = merged
            return
        }
        let content = pendingToolResults.map(ContentBlock.toolResult) + notes + [.text(text)]
        pendingToolResults = []
        messages.append(ChatMessage(role: .user, content: Self.capBlocks(content)))
    }

    /// Appends a completed (or truncated) assistant message. Messages with nothing but thinking
    /// (the reply was cut off before it began) are skipped like empty ones.
    public mutating func appendAssistant(_ message: ChatMessage) {
        guard message.role == .assistant, message.content.contains(where: { !$0.isThinking }) else { return }
        messages.append(message)
    }

    /// Appends the tool results of the last assistant message for the next model call.
    public mutating func appendToolResults(_ results: [ToolResultBlock]) {
        guard !results.isEmpty else { return }
        messages.append(ChatMessage(role: .user, content: results.map(ContentBlock.toolResult)))
    }

    /// Rewrites a pending result's JSON (used after Undo or message delivery updates).
    /// Returns false if the result is no longer pending (it was already sent).
    @discardableResult
    public mutating func updatePendingResult(toolUseId: String, transform: (JSONValue) -> JSONValue) -> Bool {
        guard let index = pendingToolResults.firstIndex(where: { $0.toolUseId == toolUseId }),
              let json = try? JSONValue.parse(pendingToolResults[index].contentJSON)
        else { return false }
        pendingToolResults[index].contentJSON = transform(json).jsonString()
        return true
    }

    /// The tool_use ids of the last assistant message that have no result yet anywhere.
    public var unansweredToolUseIds: [String] {
        guard let lastAssistantIndex = messages.lastIndex(where: { $0.role == .assistant }) else { return [] }
        let uses = messages[lastAssistantIndex].content.compactMap(\.toolUse).map(\.id)
        var answered = Set(pendingToolResults.map(\.toolUseId))
        for message in messages[(lastAssistantIndex + 1)...] {
            answered.formUnion(message.content.compactMap(\.toolResult).map(\.toolUseId))
        }
        return uses.filter { !answered.contains($0) }
    }

    /// Trims the stored history to at most `limit` messages by dropping the oldest whole turns,
    /// then removes orphaned tool_result blocks from the new first message.
    public mutating func trim(to limit: Int = Conversation.historyLimit) {
        guard messages.count > limit else { return }
        while messages.count > limit {
            // The next turn start after index 0.
            guard let nextStart = messages.indices.dropFirst().first(where: { messages[$0].startsTurn }) else { break }
            messages.removeFirst(nextStart)
        }
        guard var first = messages.first else { return }
        let liveToolUseIds = Set(messages.flatMap { $0.content.compactMap(\.toolUse).map(\.id) })
        first.content.removeAll { block in
            if let result = block.toolResult { return !liveToolUseIds.contains(result.toolUseId) }
            return false
        }
        messages[0] = first
    }

    /// Messages for the next `/chat` request.
    public func requestMessages() -> [ChatMessage] {
        messages
    }

    /// Clears everything (session end).
    public mutating func reset() {
        messages = []
        pendingToolResults = []
        pendingNotes = []
    }

    private static func capBlocks(_ content: [ContentBlock]) -> [ContentBlock] {
        guard content.count > maxBlocksPerMessage else { return content }
        // Keep all tool results (required for a valid history) and the most recent text blocks.
        let results = content.filter { $0.toolResult != nil }
        let texts = content.filter(\.isText)
        let room = max(1, maxBlocksPerMessage - results.count)
        return results + texts.suffix(room)
    }
}
