import Foundation
import Testing

@testable import MarkdownKit

/// Lines that make a naive scanner cubic or quadratic: many openers of one kind that are never closed. The
/// tokenizer scans the line at every key press, so a line right under `maxLineLength` must stay fast. The ceiling
/// is far above the real time (a few milliseconds in release), so the test only catches a change of complexity.
private func repeated(_ unit: String, to length: Int = InlineScanner.maxLineLength - 1) -> String {
    var line = ""
    while line.utf16.count + unit.utf16.count <= length { line += unit }
    return line
}

private let pathologicalLines: [String] = [
    // The case of the review: `[` and `<!--` with no `-->`.
    repeated("[[[ <!-- ", to: 9_990),
    String(repeating: "[", count: 3000) + String(repeating: "<!--", count: 1750),
    repeated("[<?"), repeated("[<![CDATA["), repeated("[<!X "), repeated("[<a "), repeated("[<a x=' "),
    repeated("[<a:b "), repeated("[<a@b "), repeated("[</a "),
    repeated("["), repeated("[a"), repeated("]"), repeated("[a]("), repeated("[a](<b "), repeated("[a](b"),
    repeated("[a]["), repeated("[a][b]"), repeated("[^"), repeated("[^a]"), repeated("[[a|"), repeated("![a]"),
    repeated("!["), repeated("[a]{"), repeated("[a]{.badge"), repeated("(", to: 9_000), repeated("`"), repeated("`a"),
    repeated("``a`"), repeated("*a"), repeated("_a"), repeated("**a_"), repeated("~~a"), repeated("==a"),
    repeated("$"), repeated("$a"), repeated("$$a"), repeated("$ a "), repeated("$1 "), repeated("!$"),
    repeated("https://a.b/c("), repeated("www.a"), repeated("a@b."), repeated("a.b@c-"), repeated("mailto:a@b"),
    repeated("<"), repeated("<a"), repeated("\\"), repeated("[\\"), repeated("[`"), repeated("[*a"), repeated("[a "),
    repeated("[a [b](c) "), repeated("[a [b][c] "), repeated("[a [b] "), repeated("![a [b] "),
    repeated("%%"), repeated("#a "), repeated("@2026-12-11 "), repeated("^a "), repeated("{"), repeated("[x]: "),
    // Destinations and titles that are never closed (the second review).
    repeated("[a](b (x"), repeated("[a](<"), repeated("[a](b \"x"), repeated("[a](b 'x"), repeated("[a](b (x) \"y"),
    "https://a.b/" + String(repeating: ")", count: 9_000), "https://a.b/" + String(repeating: "(", count: 9_000),
    repeated("<a x=' ") + ">", repeated("<a x=\" ") + ">", repeated("<a b ") + ">", repeated("a@b.c@") + ">",
    repeated("[a](b)(") + "\"", repeated("[a]: <b ") + ">", repeated("[a\\]("),
]

private let definitions = "[a]: /u\n[b]: /u\n[c]: /u\n[^a]: n\n"

@Test(arguments: pathologicalLines.indices)
func pathologicalLineStaysFast(_ index: Int) {
    let line = pathologicalLines[index]
    for text in [line, definitions + line, "- [ ] " + line, "> " + line] {
        let clock = ContinuousClock()
        let time = clock.measure { _ = MarkdownTokenizer(text) }
        let seconds = Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18
        #expect(seconds < 6, "line \(index) took \(seconds) s: \(line.prefix(30))")
    }
}

@Test func pathologicalLinesTypedIntoStayFast() {
    var tokenizer = MarkdownTokenizer(definitions + String(repeating: "[", count: 3000) + repeated("<!--", to: 7_000))
    let clock = ContinuousClock()
    let time = clock.measure { for _ in 0..<5 { tokenizer.replace(100..<100, with: "x") } }
    #expect(time < .seconds(10))
}

#if DEBUG
/// The time ceiling above only catches a cubic scan. The steps of the scanners (`tick`, counted in debug builds
/// only) are a measure that does not depend on the machine: a linear scan takes a few dozen steps per scalar at
/// most (the highest today is 21), a quadratic one hundreds, and a line four times as long takes about four times
/// as many steps, not sixteen.
@Test(arguments: pathologicalLines.indices)
func pathologicalLineStepsStayLinear(_ index: Int) {
    let line = pathologicalLines[index]
    let quarter = String(line.prefix(line.count / 4))
    for prefix in ["", definitions, "- [ ] ", "> "] {
        let full = ScanSteps.measure { _ = MarkdownTokenizer(prefix + line) }
        let short = ScanSteps.measure { _ = MarkdownTokenizer(prefix + quarter) }
        let scalars = (prefix + line).unicodeScalars.count
        #expect(full <= 40 * scalars, "line \(index): \(full) steps for \(scalars) scalars: \(line.prefix(30))")
        #expect(
            full <= 6 * max(short, 1000),
            "line \(index): \(short) steps for a quarter, \(full) for all: \(line.prefix(30))")
    }
}

@Test func theStepCounterCountsWhatTheScannersDo() {
    let steps = ScanSteps.measure { _ = MarkdownTokenizer("a [b](c) <d e='f'> https://g.h") }
    #expect(steps > 20)
    #expect(ScanSteps.measure {} == 0)
}
#endif
