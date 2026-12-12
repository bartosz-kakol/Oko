import Foundation

/// A contact reduced to plain name fields (no Contacts framework dependency).
public struct NameRecord: Sendable, Hashable {
    public let id: String
    public let given: String
    public let middle: String
    public let family: String
    public let nickname: String
    public let organization: String
    public let hasPhone: Bool

    public init(id: String, given: String = "", middle: String = "", family: String = "", nickname: String = "", organization: String = "", hasPhone: Bool = true) {
        self.id = id
        self.given = given
        self.middle = middle
        self.family = family
        self.nickname = nickname
        self.organization = organization
        self.hasPhone = hasPhone
    }

    /// "given family", or the nickname / organization when both are empty.
    public var displayName: String {
        let full = [given, family].filter { !$0.isEmpty }.joined(separator: " ")
        if !full.isEmpty { return full }
        if !nickname.isEmpty { return nickname }
        return organization
    }
}

public struct NameMatch: Sendable, Hashable {
    public let id: String
    public let score: Double

    public init(id: String, score: Double) {
        self.id = id
        self.score = score
    }
}

public enum NameMatchResult: Sendable, Equatable {
    case none
    /// Safe to act on directly.
    case unique(NameMatch)
    /// 1...5 ranked matches (a single weak match still needs confirmation).
    case ambiguous([NameMatch])
}

/// Precomputed, folded contact tokens. Build once per session.
public struct NameIndex: Sendable {
    enum Field: Sendable {
        case given, middle, family, nickname, organization

        var multiplier: Double { self == .organization ? 0.9 : 1.0 }
    }

    struct Token: Sendable {
        let folded: String
        let scalars: [UInt32]
        let field: Field
    }

    struct Entry: Sendable {
        let record: NameRecord
        let tokens: [Token]
        let givenFamily: String
        let familyGiven: String
        let sortName: String
    }

    let entries: [Entry]
}

/// Matches spoken (possibly inflected or diminutive) names to contacts.
public struct NameMatcher: Sendable {
    public static let defaultMinScore = 0.6
    public static let uniqueThreshold = 0.85
    public static let uniqueMargin = 0.15
    private static let epsilon = 1e-9

    private let diminutives: DiminutiveTable

    public init(diminutives: DiminutiveTable = .bundled) {
        self.diminutives = diminutives
    }

    // MARK: Index

    public func index(_ records: [NameRecord]) -> NameIndex {
        let entries = records.map { record -> NameIndex.Entry in
            var tokens: [NameIndex.Token] = []
            func add(_ text: String, _ field: NameIndex.Field) {
                for token in NameNormalizer.tokens(text, isQuery: false) {
                    let folded = NameNormalizer.fold(token)
                    tokens.append(.init(folded: folded, scalars: folded.unicodeScalars.map(\.value), field: field))
                }
            }
            add(record.given, .given)
            add(record.middle, .middle)
            add(record.family, .family)
            add(record.nickname, .nickname)
            add(record.organization, .organization)
            let given = NameNormalizer.fold(NameNormalizer.tokens(record.given, isQuery: false).joined(separator: " "))
            let family = NameNormalizer.fold(NameNormalizer.tokens(record.family, isQuery: false).joined(separator: " "))
            return NameIndex.Entry(
                record: record,
                tokens: tokens,
                givenFamily: [given, family].filter { !$0.isEmpty }.joined(separator: " "),
                familyGiven: [family, given].filter { !$0.isEmpty }.joined(separator: " "),
                sortName: record.displayName.lowercased(with: NameNormalizer.polishLocale)
            )
        }
        return NameIndex(entries: entries)
    }

    // MARK: Query candidates

    struct QueryToken {
        /// Folded candidate → weight (exact matching).
        var exact: [String: Double]
        /// Folded token and lemmas, used for stem-prefix and fuzzy matching.
        var bases: [[UInt32]]
    }

    func candidates(for token: String) -> QueryToken {
        var exact: [String: Double] = [:]
        func put(_ folded: String, _ weight: Double) {
            if weight > exact[folded, default: 0] { exact[folded] = weight }
        }

        let foldedToken = NameNormalizer.fold(token)
        let lemmas = PolishDeinflector.lemmas(of: token).map(NameNormalizer.fold)

        put(foldedToken, 1.0)
        for lemma in lemmas { put(lemma, 0.95) }

        // Diminutive ↔ canonical of the token itself, then of each lemma.
        var reachedCanonicals: [(String, Double)] = []
        for related in diminutives.related(foldedToken) { put(related, 0.90) }
        for canonical in diminutives.canonicals(ofDiminutive: foldedToken) { reachedCanonicals.append((canonical, 0.80)) }
        for lemma in lemmas {
            for related in diminutives.related(lemma) { put(related, 0.85) }
            for canonical in diminutives.canonicals(ofDiminutive: lemma) { reachedCanonicals.append((canonical, 0.80)) }
        }
        // Siblings: other diminutives of a reached canonical.
        for (canonical, weight) in reachedCanonicals {
            for sibling in diminutives.diminutives(ofCanonical: canonical) { put(sibling, weight) }
        }

        let bases = ([foldedToken] + lemmas).map { $0.unicodeScalars.map(\.value) }
        return QueryToken(exact: exact, bases: bases)
    }

    // MARK: Scoring

    /// Score of one query token against one contact token, and whether it was an exact match.
    func score(_ query: QueryToken, against token: NameIndex.Token) -> (score: Double, exact: Bool) {
        var best = 0.0
        var exact = false
        if let weight = query.exact[token.folded] {
            best = weight
            exact = true
        }
        if best < 0.75 {
            for base in query.bases {
                if Self.stemPrefixMatches(base, token.scalars) {
                    best = max(best, 0.75)
                    break
                }
            }
        }
        if best < 0.65 {
            for base in query.bases where Self.fuzzyMatches(base, token.scalars) {
                best = max(best, 0.65)
                break
            }
        }
        return (best * token.field.multiplier, exact && best > 0)
    }

    static func stemPrefixMatches(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        let minLength = min(a.count, b.count)
        let required = max(4, minLength - 2)
        guard minLength >= required else { return false }
        var common = 0
        while common < minLength, a[common] == b[common] { common += 1 }
        return common >= required
    }

    static func fuzzyMatches(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        let minLength = min(a.count, b.count)
        let threshold: Int
        if minLength >= 9 { threshold = 2 } else if minLength >= 5 { threshold = 1 } else { return false }
        guard abs(a.count - b.count) <= threshold else { return false }
        return damerauLevenshtein(a, b, limit: threshold) <= threshold
    }

    /// Optimal-string-alignment distance with an early exit once every cell exceeds `limit`.
    static func damerauLevenshtein(_ a: [UInt32], _ b: [UInt32], limit: Int) -> Int {
        if a == b { return 0 }
        let n = a.count, m = b.count
        if n == 0 { return m }
        if m == 0 { return n }
        var previous2 = [Int](repeating: 0, count: m + 1)
        var previous = Array(0...m)
        var current = [Int](repeating: 0, count: m + 1)
        for i in 1...n {
            current[0] = i
            var rowMin = current[0]
            for j in 1...m {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var value = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    value = min(value, previous2[j - 2] + 1)
                }
                current[j] = value
                rowMin = min(rowMin, value)
            }
            if rowMin > limit { return limit + 1 }
            (previous2, previous, current) = (previous, current, previous2)
        }
        return previous[m]
    }

    // MARK: Ranking

    public func rank(_ query: String, in index: NameIndex, limit: Int = 5, minScore: Double = NameMatcher.defaultMinScore) -> [NameMatch] {
        let queryTokens = NameNormalizer.tokens(query, isQuery: true)
        guard !queryTokens.isEmpty else { return [] }
        let candidates = queryTokens.map(candidates(for:))
        let foldedQuery = NameNormalizer.fold(queryTokens.joined(separator: " "))

        var scored: [(entry: NameIndex.Entry, score: Double)] = []
        for entry in index.entries where !entry.tokens.isEmpty {
            // All (query token, contact token) pairs, assigned greedily to distinct tokens.
            var pairs: [(q: Int, t: Int, score: Double, exact: Bool)] = []
            for (qi, candidate) in candidates.enumerated() {
                for (ti, token) in entry.tokens.enumerated() {
                    let result = score(candidate, against: token)
                    if result.score > 0 { pairs.append((qi, ti, result.score, result.exact)) }
                }
            }
            guard !pairs.isEmpty else { continue }
            pairs.sort { $0.score > $1.score }
            var usedQuery = Set<Int>(), usedToken = Set<Int>()
            var total = 0.0
            var nicknameExact = false
            for pair in pairs where !usedQuery.contains(pair.q) && !usedToken.contains(pair.t) {
                usedQuery.insert(pair.q)
                usedToken.insert(pair.t)
                total += pair.score
                if pair.exact, entry.tokens[pair.t].field == .nickname { nicknameExact = true }
            }
            var contactScore = total / Double(queryTokens.count)
            if nicknameExact { contactScore += 0.05 }
            if foldedQuery == entry.givenFamily || foldedQuery == entry.familyGiven { contactScore += 0.03 }
            contactScore = min(1.0, contactScore)
            if contactScore + Self.epsilon >= minScore {
                scored.append((entry, contactScore))
            }
        }

        scored.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > Self.epsilon { return lhs.score > rhs.score }
            if lhs.entry.record.hasPhone != rhs.entry.record.hasPhone { return lhs.entry.record.hasPhone }
            return lhs.entry.sortName.compare(rhs.entry.sortName, locale: NameNormalizer.polishLocale) == .orderedAscending
        }
        return scored.prefix(limit).map { NameMatch(id: $0.entry.record.id, score: $0.score) }
    }

    public func classify(_ ranked: [NameMatch]) -> NameMatchResult {
        guard let top = ranked.first else { return .none }
        let isClearlyAhead = ranked.count == 1 || ranked[1].score <= top.score - Self.uniqueMargin + Self.epsilon
        if top.score + Self.epsilon >= Self.uniqueThreshold && isClearlyAhead {
            return .unique(top)
        }
        return .ambiguous(Array(ranked.prefix(5)))
    }
}
