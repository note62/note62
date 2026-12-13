import Foundation
import Testing

@testable import MarkdownKit

/// MarkdownKit against the CommonMark spec and the GFM spec (issue #172). Fixtures: `Fixtures/Conformance` (the
/// examples of CommonMark 0.31.2 and of the extensions of GFM 0.29, with their licence). The reference is the HTML
/// of each example, reduced to the counts of ``ConformanceSignature``; MarkdownKit's tokens are reduced the same
/// way. What differs is written in `known-differences.json` and is not fixed here.
@Suite(.serialized) struct SpecConformanceTests {
    private static func outcome(_ suite: String, _ file: String) throws -> ConformanceOutcome {
        var outcome = ConformanceOutcome(suite: suite)
        for example in try ConformanceFixtures.examples(file) {
            let reference = ConformanceSignature(html: example.html)
            let actual = ConformanceSignature(markdown: example.markdown)
            outcome.record(
                input: String(example.example), section: example.section, markdown: example.markdown,
                keys: reference.differences(from: actual))
        }
        return outcome
    }

    @Test(arguments: [("commonmark", ConformanceFixtures.commonMark), ("gfm", ConformanceFixtures.gfm)])
    func agreesWithTheSpecExceptForTheKnownDifferences(suite: String, file: String) throws {
        let outcome = try Self.outcome(suite, file)
        print(outcome.summary)
        let problems = try KnownDifferences.verify(outcome)
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }

    @Test func agreesWithTheOwnFixturesExceptForTheKnownDifferences() throws {
        var outcome = ConformanceOutcome(suite: "note62")
        for example in try ConformanceFixtures.extras() {
            outcome.record(
                input: String(example.example), section: example.section, markdown: example.markdown,
                keys: ConformanceSignature(example.expected).differences(
                    from: ConformanceSignature(markdown: example.markdown)))
        }
        print(outcome.summary)
        let problems = try KnownDifferences.verify(outcome)
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }

    @Test func fixturesAreTheExpectedSpecs() throws {
        let commonMark = try ConformanceFixtures.examples(ConformanceFixtures.commonMark)
        #expect(commonMark.count == 652)
        #expect(commonMark.first?.section == "Tabs")
        let gfm = try ConformanceFixtures.examples(ConformanceFixtures.gfm)
        #expect(Set(gfm.map(\.section)).contains("Tables (extension)"))
        #expect(gfm.count == 28)
    }

    @Test func everyKnownDifferenceHasADescribedCategory() throws {
        let known = try KnownDifferences.load()
        for (suite, entries) in known.entries {
            for (input, entry) in entries {
                #expect(known.categories[entry.category] != nil, "\(suite) \(input): unknown category")
            }
        }
        #expect(known.categories.values.allSatisfy { ["bug", "intentional", "limitation"].contains($0.kind) })
    }

    // MARK: The signatures themselves

    @Test func signatureOfHTMLCountsTheElements() {
        let html = "<h2>A</h2>\n<ul>\n<li><input type=\"checkbox\"> <em>x</em> <code>c</code></li>\n</ul>"
        let signature = ConformanceSignature(html: html + "<pre><code>b</code></pre><hr />")
        #expect(
            signature
                == ConformanceSignature([
                    "h2": 1, "codeBlock": 1, "codeSpan": 1, "hr": 1, "item": 1, "task": 1, "em": 1,
                ]))
        #expect(
            ConformanceSignature(html: "<blockquote><blockquote>a</blockquote></blockquote>").counts == ["quote": 1])
    }

    @Test func signatureOfMarkdownCountsTheElements() {
        let text =
            "# H\n\n> q\n\n- [ ] a *b* **c** ~~d~~ `e` [f](g) ![h](i)\n\n---\n\n    code\n\n    more\n\n```\nfence\n```\n"
        let expected: [String: Int] = [
            "h1": 1, "quote": 1, "item": 1, "task": 1, "em": 1, "strong": 1, "del": 1, "codeSpan": 1, "link": 1,
            "image": 1, "hr": 1, "codeBlock": 2,
        ]
        #expect(ConformanceSignature(markdown: text) == ConformanceSignature(expected))
    }
}
