import Foundation

/// Splits reply text that uses `{{shown|spoken}}` markers into what the screen shows and what
/// the voice says.
///
/// The proxy's system prompt asks the model to write every number this way, for example
/// `o {{7:30|siódmej trzydzieści}}`. Text outside markers goes to both outputs. A marker's
/// text is held back until the marker closes, so the speech chunker never sees half of one.
///
/// Malformed markers degrade instead of failing:
/// - no `|`: the text is used for both outputs;
/// - unclosed at `flush()` or longer than `maxMarkerLength`: the parts read so far are emitted.
public struct SpeechMarkupSplitter: Sendable {
    public struct Output: Equatable, Sendable {
        public var display: String
        public var spoken: String

        public init(display: String = "", spoken: String = "") {
            self.display = display
            self.spoken = spoken
        }
    }

    public static let maxMarkerLength = 300

    private enum State: Sendable { case plain, shown, spoken }

    private var state = State.plain
    /// A lone `{` or `}` at the end of a delta: it may start a delimiter.
    private var carry = ""
    private var shown = ""
    private var spoken = ""

    /// Markers that were unclosed or too long. For metrics only.
    public private(set) var malformedCount = 0
    /// Digits written outside markers. For metrics only.
    public private(set) var unmarkedDigitCount = 0

    public init() {}

    public mutating func append(_ delta: String) -> Output {
        var output = Output()
        let characters = Array(carry + delta)
        carry = ""
        var i = 0
        while i < characters.count {
            let character = characters[i]
            let next: Character? = i + 1 < characters.count ? characters[i + 1] : nil
            let isLast = i + 1 == characters.count
            switch state {
            case .plain:
                if character == "{" {
                    if isLast { carry = "{"; i += 1; continue }
                    if next == "{" { state = .shown; i += 2; continue }
                }
                if character.isNumber { unmarkedDigitCount += 1 }
                output.display.append(character)
                output.spoken.append(character)
            case .shown, .spoken:
                if character == "}" {
                    if isLast { carry = "}"; i += 1; continue }
                    if next == "}" { close(into: &output); i += 2; continue }
                }
                if state == .shown, character == "|" {
                    state = .spoken
                } else if state == .shown {
                    shown.append(character)
                } else {
                    spoken.append(character)
                }
                if shown.count + spoken.count > Self.maxMarkerLength {
                    malformedCount += 1
                    close(into: &output)
                }
            }
            i += 1
        }
        return output
    }

    /// Emits held-back text at the end of a text block.
    public mutating func flush() -> Output {
        var output = Output()
        let rest = carry
        carry = ""
        switch state {
        case .plain:
            output.display = rest
            output.spoken = rest
        case .shown, .spoken:
            if state == .shown { shown += rest } else { spoken += rest }
            malformedCount += 1
            close(into: &output)
        }
        return output
    }

    private mutating func close(into output: inout Output) {
        let shownText = shown.trimmingCharacters(in: .whitespaces)
        let spokenText = spoken.trimmingCharacters(in: .whitespaces)
        output.display += shownText
        output.spoken += (state == .spoken && !spokenText.isEmpty) ? spokenText : shownText
        state = .plain
        shown = ""
        spoken = ""
    }
}

public enum SpeechMarkup {
    /// The whole text split at once, e.g. a completed text block.
    public static func split(_ text: String) -> SpeechMarkupSplitter.Output {
        var splitter = SpeechMarkupSplitter()
        var output = splitter.append(text)
        let rest = splitter.flush()
        output.display += rest.display
        output.spoken += rest.spoken
        return output
    }

    public static func displayText(_ text: String) -> String { split(text).display }
}
