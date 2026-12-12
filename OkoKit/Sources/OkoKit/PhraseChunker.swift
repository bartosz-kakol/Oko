import Foundation

/// Splits streamed reply text into phrases for the TTS socket.
public struct PhraseChunker: Sendable {
    public static let maxPhraseLength = 120
    private static let terminators: Set<Character> = [".", "!", "?", "…", ":", ";"]

    private var buffer = ""

    public init() {}

    /// Appends a `text_delta` and returns any complete phrases.
    public mutating func append(_ delta: String) -> [String] {
        buffer += delta
        var phrases: [String] = []
        while let phrase = nextPhrase() {
            if !phrase.isEmpty { phrases.append(phrase) }
        }
        return phrases
    }

    /// Emits the remainder at `message_stop`.
    public mutating func flush() -> [String] {
        let rest = Self.sanitize(buffer)
        buffer = ""
        return rest.isEmpty ? [] : [rest]
    }

    private mutating func nextPhrase() -> String? {
        // A terminator followed by whitespace ends a phrase.
        var previous: Character?
        var index = buffer.startIndex
        while index < buffer.endIndex {
            let character = buffer[index]
            if let previous, Self.terminators.contains(previous), character.isWhitespace {
                let phrase = String(buffer[buffer.startIndex..<index])
                buffer = String(buffer[index...])
                return Self.sanitize(phrase)
            }
            previous = character
            index = buffer.index(after: index)
        }

        // Otherwise cut long buffers at the last space or comma within the limit.
        guard buffer.count >= Self.maxPhraseLength else { return nil }
        let limitIndex = buffer.index(buffer.startIndex, offsetBy: Self.maxPhraseLength)
        let head = buffer[buffer.startIndex..<limitIndex]
        let cut: String.Index
        if let last = head.lastIndex(where: { $0 == " " || $0 == "," }), last > buffer.startIndex {
            cut = buffer.index(after: last)
        } else {
            cut = limitIndex
        }
        let phrase = String(buffer[buffer.startIndex..<cut])
        buffer = String(buffer[cut...])
        return Self.sanitize(phrase)
    }

    /// Removes markdown characters and URLs and collapses whitespace.
    public static func sanitize(_ text: String) -> String {
        var result = text.replacing(/https?:\/\/\S+/, with: "")
        result = result.replacing(/www\.\S+/, with: "")
        result.removeAll { "*_#`".contains($0) }
        return result
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
