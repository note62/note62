import Foundation
import Testing

@testable import MarkdownKit

/// A line of thousands of list markers (`- - - … x`) opens one nested item per marker. Every marker used to rescan
/// the rest of the line for a thematic break, so the cost was quadratic (10 000 markers took 5 s). The ceiling is
/// far above the real time (milliseconds) and only catches a change of complexity.
@Test(arguments: ["- ", "* ", "+ ", "1. ", "> ", "- > ", "-\t", "_ "])
func runOfMarkersStaysFast(_ unit: String) {
    let line = String(repeating: unit, count: 20_000 / max(1, unit.count / 2)) + "x"
    for text in [line, "a\n" + line, line + "\nb"] {
        let clock = ContinuousClock()
        let time = clock.measure { _ = MarkdownTokenizer(text) }
        #expect(time < .seconds(1), "\(unit.debugDescription) took \(time)")
    }
}

@Test func longRunOfDashMarkersKeepsEveryMarker() {
    let tokenizer = MarkdownTokenizer(String(repeating: "- ", count: 20_000) + "x")
    #expect(tokenizer.tokens.filter { $0.kind == .listMarker }.count == 20_000)
}

@Test func runOfDashMarkersIsNestedLists() {
    let tokenizer = MarkdownTokenizer("- - - x")
    #expect(tokenizer.tokens.filter { $0.kind == .listMarker }.count == 3)
}

@Test func runOfDashMarkersOnlyIsThematicBreak() {
    let tokenizer = MarkdownTokenizer("- - -")
    #expect(tokenizer.tokens.filter { $0.kind == .listMarker }.isEmpty)
}

@Test func markersAfterAnotherCharacterAreStillChecked() {
    // The failed scan from `-` must not hide the break that follows `> `: `> - - -` is a quote with a break.
    let tokenizer = MarkdownTokenizer("> - - -")
    #expect(tokenizer.tokens.filter { $0.kind == .listMarker }.isEmpty)
    let mixed = MarkdownTokenizer("- * * *")
    #expect(mixed.tokens.filter { $0.kind == .listMarker }.count == 1)
}
