import Foundation

/// Normalization and folding shared by queries and contact names.
enum NameNormalizer {
    static let polishLocale = Locale(identifier: "pl_PL")

    static let polishStopWords: Set<String> = [
        "do", "dla", "z", "ze", "od", "u", "o", "pan", "pani", "pana", "panu", "panem", "panią", "państwa",
    ]
    static let englishStopWords: Set<String> = ["to", "the", "mr", "mrs", "ms", "dr"]

    /// Lowercases, strips punctuation except `-` and `'`, and tokenizes on whitespace.
    /// Hyphenated tokens yield the whole token and each part.
    static func tokens(_ text: String, isQuery: Bool) -> [String] {
        let lowered = text.lowercased(with: polishLocale)
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
        let cleaned = String(lowered.map { character -> Character in
            if character.isLetter || character.isNumber || character == "-" || character == "'" { return character }
            return " "
        })
        var tokens: [String] = []
        for raw in cleaned.split(whereSeparator: \.isWhitespace).map(String.init) {
            var token = raw.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if isQuery {
                if polishStopWords.contains(token) || englishStopWords.contains(token) { continue }
                if token.hasSuffix("'s") {
                    token.removeLast(2)
                } else if token.hasSuffix("'") {
                    token.removeLast()
                }
            }
            token = token.trimmingCharacters(in: CharacterSet(charactersIn: "'-"))
            guard !token.isEmpty else { continue }
            tokens.append(token)
            if token.contains("-") {
                tokens.append(contentsOf: token.split(separator: "-").map(String.init).filter { !$0.isEmpty })
            }
        }
        return tokens
    }

    private static let polishFolding: [Character: Character] = [
        "ą": "a", "ć": "c", "ę": "e", "ł": "l", "ń": "n", "ó": "o", "ś": "s", "ź": "z", "ż": "z",
    ]

    /// Folds Polish letters and other diacritics: "Łukasz" → "lukasz".
    static func fold(_ text: String) -> String {
        let mapped = String(text.lowercased(with: polishLocale).map { polishFolding[$0] ?? $0 })
        return mapped.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: polishLocale)
    }
}
