import Foundation
import Testing
@testable import OkoNameMatch

@Suite("OkoNameMatch")
struct OkoNameMatchTests {
    static let records: [NameRecord] = [
        NameRecord(id: "anna_k", given: "Anna", family: "Kowalska"),
        NameRecord(id: "anna_n", given: "Anna", family: "Nowak"),
        NameRecord(id: "jakub", given: "Jakub", family: "Wiśniewski"),
        NameRecord(id: "marek", given: "Marek", family: "Zieliński"),
        NameRecord(id: "pawel", given: "Paweł", family: "Lewandowski"),
        NameRecord(id: "kasia", given: "Katarzyna", family: "Nowak"),
        NameRecord(id: "gosia", given: "Małgorzata", family: "Wójcik"),
        NameRecord(id: "tomasz", given: "Tomasz", family: "Kamiński"),
        NameRecord(id: "lukasz", given: "Lukasz", family: "Dabrowski"),
        NameRecord(id: "jan", given: "Jan", family: "Kowalski"),
        NameRecord(id: "mama", nickname: "Mama"),
        NameRecord(id: "robert", given: "Robert", family: "Smith"),
    ]

    let matcher = NameMatcher()
    var index: NameIndex { matcher.index(Self.records) }

    func classify(_ query: String) -> NameMatchResult {
        matcher.classify(matcher.rank(query, in: index))
    }

    @Test("Unique matches", arguments: [
        ("Ani Kowalskiej", "anna_k"),
        ("Anię Nowak", "anna_n"),
        ("Kubie", "jakub"),
        ("Jakubowi", "jakub"),
        ("Markiem", "marek"),
        ("Pawłem", "pawel"),
        ("Kasi", "kasia"),
        ("Gosi", "gosia"),
        ("Tomkiem", "tomasz"),
        ("Łukaszowi", "lukasz"),
        ("Kowalskiemu", "jan"),
        ("Kowalskiej", "anna_k"),
        ("mamie", "mama"),
        ("Bob's", "robert"),
        ("Wiśniewskiemu", "jakub"),
    ])
    func unique(query: String, expectedId: String) {
        let result = classify(query)
        guard case .unique(let match) = result else {
            Issue.record("Expected unique \(expectedId) for \(query), got \(result)")
            return
        }
        #expect(match.id == expectedId)
    }

    @Test func aniaIsAmbiguousBetweenBothAnnas() {
        let result = classify("Ania")
        guard case .ambiguous(let matches) = result else {
            Issue.record("Expected ambiguous, got \(result)")
            return
        }
        #expect(Set(matches.prefix(2).map(\.id)) == ["anna_k", "anna_n"])
        #expect(matches.prefix(2).allSatisfy { $0.score >= 0.85 })
    }

    @Test func nowakIsAmbiguous() {
        let result = classify("Nowak")
        guard case .ambiguous(let matches) = result else {
            Issue.record("Expected ambiguous, got \(result)")
            return
        }
        #expect(Set(matches.map(\.id)) == ["anna_n", "kasia"])
    }

    @Test func zenonMatchesNobody() {
        #expect(classify("Zenon") == .none)
    }

    @Test func misrecognizedJakupRanksJakubFirstButAmbiguous() {
        let ranked = matcher.rank("Jakup", in: index)
        #expect(ranked.first?.id == "jakub")
        // The fuzzy rule alone scores 0.65; the stem-prefix rule (0.75) also applies to
        // "jaku|p" vs "jaku|b". Either way it stays below the unique threshold.
        #expect((ranked.first?.score ?? 0) < 0.85)
        #expect((ranked.first?.score ?? 0) >= 0.65)
        guard case .ambiguous = matcher.classify(ranked) else {
            Issue.record("Expected ambiguous")
            return
        }
    }

    @Test func stopWordsAreIgnored() {
        guard case .unique(let match) = classify("do Kasi") else {
            Issue.record("Expected unique")
            return
        }
        #expect(match.id == "kasia")
    }

    @Test func foldingHandlesMissingDiacritics() {
        #expect(NameNormalizer.fold("Łukasz Dąbrowski") == "lukasz dabrowski")
        #expect(NameNormalizer.fold("Żaneta") == "zaneta")
    }

    @Test func hyphenatedTokensYieldParts() {
        #expect(NameNormalizer.tokens("Kowalska-Nowak", isQuery: false) == ["kowalska-nowak", "kowalska", "nowak"])
    }

    @Test func deinflectionExamples() {
        #expect(PolishDeinflector.lemmas(of: "markiem").contains("marek"))
        #expect(PolishDeinflector.lemmas(of: "magdzie").contains("magda"))
        #expect(PolishDeinflector.lemmas(of: "oldze").contains("olga"))
        #expect(PolishDeinflector.lemmas(of: "piotrze").contains("piotr"))
        #expect(PolishDeinflector.lemmas(of: "marcie").contains("marta"))
        #expect(PolishDeinflector.lemmas(of: "agnieszce").contains("agnieszka"))
        #expect(PolishDeinflector.lemmas(of: "michale").contains("michał"))
        #expect(PolishDeinflector.lemmas(of: "julii").contains("julia"))
        #expect(PolishDeinflector.lemmas(of: "jasiu").contains("jaś"))
        #expect(PolishDeinflector.lemmas(of: "kowalskiego").contains("kowalski"))
        #expect(PolishDeinflector.lemmas(of: "białego").contains("biały"))
        #expect(PolishDeinflector.lemmas(of: "tomasza").contains("tomasz"))
        #expect(PolishDeinflector.lemmas(of: "kazia").contains("kazio"))
    }

    @Test func performanceWithFiveThousandContacts() {
        let given = ["Anna", "Jakub", "Marek", "Paweł", "Katarzyna", "Tomasz", "Ewa", "Piotr", "Zofia", "Michał"]
        let family = ["Nowak", "Kowalski", "Wiśniewska", "Wójcik", "Kamiński", "Lewandowska", "Zieliński", "Szymański"]
        let records = (0..<5000).map { i in
            NameRecord(id: "\(i)", given: given[i % given.count], family: family[(i / given.count) % family.count] + "\(i % 7)")
        }
        let index = matcher.index(records)
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = matcher.rank("Kubie Nowakowi", in: index) }
        #if DEBUG
        let limit = Duration.milliseconds(1000)
        #else
        let limit = Duration.milliseconds(50)
        #endif
        #expect(elapsed < limit, "rank took \(elapsed)")
    }
}
