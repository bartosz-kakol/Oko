import Foundation
import Testing
@testable import OkoKit

@Suite("SpeechMarkup")
struct SpeechMarkupTests {
    typealias Output = SpeechMarkupSplitter.Output

    @Test func splitsAMarker() {
        let output = SpeechMarkup.split("Budzik na {{7:30|siódmą trzydzieści}}.")
        #expect(output == Output(display: "Budzik na 7:30.", spoken: "Budzik na siódmą trzydzieści."))
    }

    @Test func plainTextGoesToBoth() {
        let output = SpeechMarkup.split("Gotowe. {Nawiasy} zostają.")
        #expect(output == Output(display: "Gotowe. {Nawiasy} zostają.", spoken: "Gotowe. {Nawiasy} zostają."))
    }

    @Test func trimsPartsAndHandlesSeveralMarkers() {
        let output = SpeechMarkup.split("Od {{ 8 | ósmej }} do {{16|szesnastej}}")
        #expect(output == Output(display: "Od 8 do 16", spoken: "Od ósmej do szesnastej"))
    }

    @Test func markerWithoutSpokenPartIsUsedForBoth() {
        #expect(SpeechMarkup.split("Numer {{112}}.") == Output(display: "Numer 112.", spoken: "Numer 112."))
        #expect(SpeechMarkup.split("Numer {{112|}}.") == Output(display: "Numer 112.", spoken: "Numer 112."))
    }

    @Test func extraPipeBelongsToSpokenPart() {
        #expect(SpeechMarkup.split("{{a|b|c}}") == Output(display: "a", spoken: "b|c"))
    }

    /// Feeding the text split at every position gives the same result as one delta.
    @Test func delimitersSplitAcrossDeltas() {
        let text = "Jest {{−5°C|minus pięć stopni}}, a jutro {{3°C|trzy stopnie}}}."
        let whole = SpeechMarkup.split(text)
        let characters = Array(text)
        for cut in 0...characters.count {
            var splitter = SpeechMarkupSplitter()
            var output = splitter.append(String(characters[..<cut]))
            for part in [splitter.append(String(characters[cut...])), splitter.flush()] {
                output.display += part.display
                output.spoken += part.spoken
            }
            #expect(output == whole, "cut at \(cut)")
        }
        #expect(whole == Output(display: "Jest −5°C, a jutro 3°C}.", spoken: "Jest minus pięć stopni, a jutro trzy stopnie}."))
    }

    @Test func charByCharStreaming() {
        var splitter = SpeechMarkupSplitter()
        var output = Output()
        for character in "o {{21:37|dwudziestej pierwszej trzydzieści siedem}} wieczorem" {
            let part = splitter.append(String(character))
            output.display += part.display
            output.spoken += part.spoken
        }
        let rest = splitter.flush()
        output.display += rest.display
        output.spoken += rest.spoken
        #expect(output == Output(display: "o 21:37 wieczorem", spoken: "o dwudziestej pierwszej trzydzieści siedem wieczorem"))
        #expect(splitter.malformedCount == 0)
        #expect(splitter.unmarkedDigitCount == 0)
    }

    @Test func markerTextIsHeldBackUntilItCloses() {
        var splitter = SpeechMarkupSplitter()
        #expect(splitter.append("Za {{5|pię") == Output(display: "Za ", spoken: "Za "))
        #expect(splitter.append("ć}} minut") == Output(display: "5 minut", spoken: "pięć minut"))
    }

    @Test func unclosedMarkerIsEmittedAtFlush() {
        var splitter = SpeechMarkupSplitter()
        _ = splitter.append("O {{7:30|siódmej")
        #expect(splitter.flush() == Output(display: "7:30", spoken: "siódmej"))
        #expect(splitter.malformedCount == 1)

        var shownOnly = SpeechMarkupSplitter()
        _ = shownOnly.append("O {{7:30}")
        #expect(shownOnly.flush() == Output(display: "7:30}", spoken: "7:30}"))
    }

    @Test func overlongMarkerIsCut() {
        var splitter = SpeechMarkupSplitter()
        let long = String(repeating: "a", count: SpeechMarkupSplitter.maxMarkerLength + 10)
        let output = splitter.append("{{" + long)
        // The marker is cut and the rest continues as plain text.
        #expect(output.display == long)
        #expect(output.spoken == long)
        #expect(splitter.malformedCount == 1)
        #expect(splitter.flush() == Output())
    }

    @Test func countsDigitsOutsideMarkers() {
        var splitter = SpeechMarkupSplitter()
        _ = splitter.append("O 7:30, czyli {{7:30|siódmej trzydzieści}}")
        #expect(splitter.unmarkedDigitCount == 3)
    }
}
