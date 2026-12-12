import Foundation

/// Generates lemma candidates for inflected Polish name forms.
enum PolishDeinflector {
    /// Suffix rules: ending → replacements. Each matching rule is applied once; rules do not chain.
    static let rules: [(ending: String, replacements: [String])] = [
        // Adjectival surnames, masculine
        ("iego", ["i"]), ("iemu", ["i"]), ("im", ["i"]), ("ego", ["y"]), ("emu", ["y"]), ("ym", ["y"]),
        // Adjectival surnames, feminine
        ("iej", ["a"]), ("ej", ["a"]),
        // Masculine dative / instrumental
        ("owi", [""]), ("iem", [""]), ("em", [""]),
        // Locative / dative with alternation
        ("dzie", ["da"]), ("dze", ["ga"]), ("rze", ["ra", "r"]), ("cie", ["ta"]), ("ce", ["ka"]),
        ("le", ["ła", "ł"]), ("ie", ["a", ""]), ("ii", ["ia"]),
        // Soft vocatives
        ("siu", ["ś"]), ("ziu", ["ź"]), ("ciu", ["ć"]), ("niu", ["ń"]),
        // Feminine -a declension
        ("ą", ["a"]), ("ę", ["a"]), ("y", ["a"]), ("i", ["a", "ia"]), ("o", ["a"]), ("u", ["a", ""]),
        // Masculine genitive / accusative
        ("a", ["", "o"]),
    ]

    private static let vowels: Set<Character> = ["a", "ą", "e", "ę", "i", "o", "ó", "u", "y"]

    /// Lemma candidates for a lowercase token (with diacritics). The token itself is not included.
    static func lemmas(of token: String) -> Set<String> {
        var candidates = Set<String>()
        for rule in rules where token.hasSuffix(rule.ending) {
            let stem = String(token.dropLast(rule.ending.count))
            guard stem.count >= 2 else { continue }
            for replacement in rule.replacements {
                candidates.insert(stem + replacement)
            }
        }
        // Fleeting-e: consonant + k/ł at the end → insert "e" before the final letter.
        for candidate in candidates {
            if let variant = fleetingE(candidate) { candidates.insert(variant) }
        }
        candidates.remove(token)
        return candidates
    }

    static func fleetingE(_ word: String) -> String? {
        guard word.count >= 3, let last = word.last, last == "k" || last == "ł" else { return nil }
        let beforeLast = word[word.index(word.endIndex, offsetBy: -2)]
        guard beforeLast.isLetter, !vowels.contains(beforeLast) else { return nil }
        var result = word
        result.insert("e", at: result.index(before: result.endIndex))
        return result
    }
}
