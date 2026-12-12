import Foundation

/// Bidirectional diminutive ↔ canonical given-name table. Keys are folded.
public struct DiminutiveTable: Sendable {
    private let canonicalToDiminutives: [String: Set<String>]
    private let diminutiveToCanonicals: [String: Set<String>]

    /// Builds a table from `canonical → [diminutive]` entries (any case, with diacritics).
    public init(entries: [String: [String]]) {
        var forward: [String: Set<String>] = [:]
        var backward: [String: Set<String>] = [:]
        for (canonical, diminutives) in entries {
            let key = NameNormalizer.fold(canonical.lowercased(with: NameNormalizer.polishLocale))
            for diminutive in diminutives {
                let value = NameNormalizer.fold(diminutive.lowercased(with: NameNormalizer.polishLocale))
                guard value != key else { continue }
                forward[key, default: []].insert(value)
                backward[value, default: []].insert(key)
            }
        }
        canonicalToDiminutives = forward
        diminutiveToCanonicals = backward
    }

    /// The Polish and English tables bundled with the module.
    public static let bundled: DiminutiveTable = {
        var merged: [String: [String]] = [:]
        for name in ["diminutives_pl", "diminutives_en"] {
            guard let url = Bundle.module.url(forResource: name, withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let entries = try? JSONDecoder().decode([String: [String]].self, from: data)
            else { continue }
            merged.merge(entries) { $0 + $1 }
        }
        return DiminutiveTable(entries: merged)
    }()

    /// Names related to a folded name in either direction (diminutive ↔ canonical).
    func related(_ folded: String) -> Set<String> {
        canonicalToDiminutives[folded, default: []].union(diminutiveToCanonicals[folded, default: []])
    }

    /// Canonical names for a folded diminutive.
    func canonicals(ofDiminutive folded: String) -> Set<String> {
        diminutiveToCanonicals[folded, default: []]
    }

    /// Diminutives of a folded canonical name.
    func diminutives(ofCanonical folded: String) -> Set<String> {
        canonicalToDiminutives[folded, default: []]
    }
}
