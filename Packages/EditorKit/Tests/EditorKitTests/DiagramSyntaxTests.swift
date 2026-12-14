import Foundation
import Testing

@testable import EditorKit

/// The tokenizer of diagram sources (docs/03): what it recognizes per language, and what it leaves alone.
@Suite struct DiagramSyntaxTests {
    /// `kind:text` of every token of `text`, in order.
    private func described(_ text: String, _ language: DiagramLanguage) -> [String] {
        let model = DiagramSyntaxModel(text, language: language)
        let units = Array(text.utf16)
        return model.allTokens.map { token in
            let word = String(decoding: units[token.range], as: UTF16.self)
            return "\(token.kind):\(word.trimmingCharacters(in: .newlines))"
        }
    }

    @Test func mermaidFlowchart() {
        let tokens = described("flowchart TD\n    A[Start] --> B{Is it?}\n    B -->|yes| C((Done))\n", .mermaid)
        #expect(
            tokens == [
                "keyword:flowchart", "keyword:TD", "string:[Start]", "operator:-->", "string:{Is it?}",
                "operator:-->", "string:|yes|", "string:((Done))",
            ])
    }

    @Test func mermaidSequenceDiagram() {
        let text = "sequenceDiagram\n  participant A as Alice\n  A->>B: Hello, 2 times\n  Note over A,B: left of\n"
        #expect(
            described(text, .mermaid) == [
                "keyword:sequenceDiagram", "keyword:participant", "keyword:as", "operator:->>", "string:Hello, 2 times",
                "keyword:Note", "keyword:over", "string:left of",
            ])
    }

    @Test func mermaidCommentsAndDirectives() {
        let text = "%%{init: {'theme': 'dark'}}%%\n%% a comment --> not an arrow\nstateDiagram-v2\n"
        #expect(
            described(text, .mermaid) == [
                "keyword:%%{init: {'theme': 'dark'}}%%", "comment:%% a comment --> not an arrow",
                "keyword:stateDiagram-v2",
            ])
    }

    @Test func mermaidNumbersAndEdgeStyles() {
        let text = "gantt\n  dateFormat YYYY-MM-DD\n  A1 ==> B2\n  C -.-> D\n  E --x F\n"
        let tokens = described(text, .mermaid)
        #expect(tokens.contains("keyword:gantt"))
        #expect(tokens.contains("keyword:dateFormat"))
        #expect(tokens.contains("operator:==>"))
        #expect(tokens.contains("operator:-.->"))
        #expect(tokens.contains("operator:--x"))
        // `A1` and `B2` are names, not numbers.
        #expect(!tokens.contains { $0.hasPrefix("number:") })
        #expect(described("pie\n  \"Dogs\" : 386\n", .mermaid) == ["keyword:pie", "string:\"Dogs\"", "number:386"])
    }

    @Test func plantUMLSequence() {
        let text = "@startuml\nparticipant Alice\nAlice -> Bob : Hello 'there'\nBob --> Alice\n' a comment\n@enduml\n"
        #expect(
            described(text, .plantuml) == [
                "keyword:@startuml", "keyword:participant", "operator:->", "string:Hello 'there'", "operator:-->",
                "comment:' a comment", "keyword:@enduml",
            ])
    }

    @Test func plantUMLClassDiagramAndDirectives() {
        let text =
            "!include <C4/C4_Container>\nskinparam monochrome true\nclass Foo\nFoo <|-- Bar\nFoo *-- Baz\nFoo ..> Qux\n"
        let tokens = described(text, .plantuml)
        #expect(tokens.starts(with: ["keyword:!include", "keyword:skinparam", "keyword:class"]))
        #expect(tokens.contains("operator:<|--"))
        #expect(tokens.contains("operator:*--"))
        #expect(tokens.contains("operator:..>"))
    }

    @Test func plantUMLBlockCommentSpansLines() {
        let text = "@startuml\n/' first\nsecond\n\nthird '/ Alice -> Bob\n@enduml\n"
        let tokens = DiagramSyntaxModel(text, language: .plantuml).allTokens
        let comments = tokens.filter { $0.kind == .comment }
        #expect(comments.count == 4)
        #expect(comments.map(\.continues) == [true, true, true, false])
        #expect(described(text, .plantuml).suffix(3) == ["comment:third '/", "operator:->", "keyword:@enduml"])
    }

    @Test func plantUMLLabelsInBrackets() {
        let text = "[Component] --> (Use case)\nif (done?) then (yes)\n"
        let tokens = described(text, .plantuml)
        #expect(tokens.contains("string:[Component]"))
        #expect(tokens.contains("string:(Use case)"))
        #expect(tokens.contains("string:(yes)"))
    }

    @Test func graphvizStatements() {
        let text =
            "digraph G {\n  rankdir=LR; // direction\n  a -> b [label=\"x\\\"y\", weight=2.5];\n"
            + "  # preprocessor\n  /* block */ c -- d\n}\n"
        #expect(
            described(text, .graphviz) == [
                "keyword:digraph", "comment:// direction", "operator:->", "string:\"x\\\"y\"", "number:2.5",
                "comment:# preprocessor", "comment:/* block */", "operator:--",
            ])
    }

    @Test func graphvizKeywordsDoNotCareAboutCase() {
        let tokens = described("STRICT Graph { Node [shape=box] }", .graphviz)
        #expect(tokens == ["keyword:STRICT", "keyword:Graph", "keyword:Node"])
    }

    @Test func anUnclosedStringEndsAtTheEndOfTheLine() {
        #expect(
            described("A --> B\n\"open --> text\nC --> D\n", .mermaid) == [
                "operator:-->", "string:\"open --> text", "operator:-->",
            ])
    }

    @Test func aCommentAtTheEndOfTheLine() {
        #expect(described("a -> b // note", .graphviz) == ["operator:->", "comment:// note"])
        #expect(described("a -> b /* open", .graphviz) == ["operator:->", "comment:/* open"])
        #expect(described("Bob -> Alice\n/' open", .plantuml).last == "comment:/' open")
    }

    @Test func unknownTextStaysPlainAndDoesNotBreakTheLine() {
        #expect(described("§§§ ??? ~~~ @@@ \u{1F600} --> x", .mermaid) == ["operator:-->"])
        #expect(described("", .plantuml).isEmpty)
        #expect(described("\n\n", .graphviz).isEmpty)
    }

    @Test func offsetsCountUTF16Units() {
        let model = DiagramSyntaxModel("A[\u{1F600}] --> B\n", language: .mermaid)
        #expect(model.allTokens.map(\.range) == [1..<5, 6..<9])
    }

    @Test func languageOfAnInfoString() {
        #expect(DiagramLanguage(info: "Mermaid") == .mermaid)
        #expect(DiagramLanguage(info: "puml") == .plantuml)
        #expect(DiagramLanguage(info: "dot") == .graphviz)
        #expect(DiagramLanguage(info: "graphviz") == .graphviz)
        #expect(DiagramLanguage(info: "swift") == nil)
        #expect(DiagramLanguage(info: "") == nil)
    }
}

/// The incremental model gives what a fresh scan gives.
@Suite struct DiagramSyntaxModelTests {
    private let sample = """
        @startuml
        /' header
        comment '/
        Alice -> Bob : Hello
        ' line comment
        participant "Carol" as C
        @enduml

        """

    private func check(_ text: String, edits: [(Range<Int>, String)], _ language: DiagramLanguage) {
        var model = DiagramSyntaxModel(text, language: language)
        var current = Array(text.utf16)
        for (range, replacement) in edits {
            model.replace(range, with: replacement)
            current.replaceSubrange(range, with: Array(replacement.utf16))
            let fresh = DiagramSyntaxModel(String(decoding: current, as: UTF16.self), language: language)
            #expect(model.allTokens == fresh.allTokens, "after replacing \(range) with \(replacement.debugDescription)")
            #expect(model.length == current.count)
        }
    }

    @Test func typingKeepsTheTokensOfAFreshScan() {
        let length = sample.utf16.count
        check(
            sample,
            edits: [
                (0..<0, "x"), (5..<5, "\n"), (length..<length, "Bob --> Alice\n"), (20..<24, ""), (3..<9, "'/"),
                (0..<0, "/' "), (10..<11, "\n\n"), (1..<5, "Z"),
            ], .plantuml)
    }

    @Test func openingAndClosingABlockCommentChangesTheLinesAfterIt() {
        let text = "a -> b\nc -> d\ne -> f\ng -> h\n"
        check(
            text,
            edits: [(2..<2, "/* "), (15..<15, " */"), (2..<5, ""), (0..<0, "/*"), (20..<20, "*/ ")], .graphviz)
        var model = DiagramSyntaxModel(text, language: .graphviz)
        let dirty = model.replace(0..<0, with: "/* ")
        #expect(dirty.upperBound == model.length)
        #expect(model.tokens(in: 10..<14).allSatisfy { $0.kind == .comment })
    }

    @Test func aTypedCharacterRescansOnlyItsLine() {
        let text = String(repeating: "A --> B\n", count: 1000)
        var model = DiagramSyntaxModel(text, language: .mermaid)
        let dirty = model.replace(4000..<4000, with: "x")
        #expect(dirty == 4000..<4009)
    }

    @Test func tokensInARange() {
        let model = DiagramSyntaxModel("A --> B\nC --> D\n", language: .mermaid)
        #expect(model.tokens(in: 8..<16).map(\.range) == [10..<13])
        #expect(model.tokens(in: 0..<0).isEmpty)
    }

    /// The units the scans of labels read on one line of `count` unclosed openers.
    private func labelSteps(_ opener: String, count: Int, _ language: DiagramLanguage) -> (steps: Int, length: Int) {
        let units = Array(String(repeating: opener, count: count).utf16)
        var run = DiagramLineRun(
            units: units, lo: 0, end: units.count, language: language, rules: DiagramRules.rules(for: language),
            base: 0)
        run.scanLine(inComment: false)
        return (run.labelSteps, units.count)
    }

    @Test func unclosedLabelsAreScannedInLinearTime() {
        for (opener, language) in [("a[", DiagramLanguage.mermaid), ("a(", .mermaid), ("[x ", .plantuml)] {
            let small = labelSteps(opener, count: 16_000, language)
            let big = labelSteps(opener, count: 32_000, language)
            // A few times the length of the line, and twice the line is about twice the steps.
            #expect(small.steps <= 5 * small.length)
            #expect(big.steps <= 5 * big.length)
            #expect(Double(big.steps) <= 2.5 * Double(small.steps))
        }
    }

    @Test func labelsStillCloseOnALongLineWithinTheBudget() {
        let text = String(repeating: "A[text] --> ", count: 2_000) + "B"
        let model = DiagramSyntaxModel(text, language: .mermaid)
        #expect(model.allTokens.filter { $0.kind == .string }.count == 2_000)
    }

    @Test func aLongRunWithoutALineIsReadForArrowsOnce() {
        let units = Array((String(repeating: "<", count: 32_000) + " a --> b").utf16)
        var run = DiagramLineRun(
            units: units, lo: 0, end: units.count, language: .mermaid, rules: DiagramRules.rules(for: .mermaid),
            base: 0)
        run.scanLine(inComment: false)
        // The first `<` remembers where the run ends, the others start no new scan; the arrow after it still counts.
        #expect(run.arrowlessUntil == 32_000)
        #expect(run.tokens.filter { $0.kind == .operator }.count == 1)
    }

    @Test func aPlantUMLBracketWithoutAnEndIsSearchedOnce() {
        let units = Array(String(repeating: "a --[", count: 8_000).utf16)
        var run = DiagramLineRun(
            units: units, lo: 0, end: units.count, language: .plantuml, rules: DiagramRules.rules(for: .plantuml),
            base: 0)
        run.scanLine(inComment: false)
        #expect(run.noBracketFrom == 4)
        #expect(run.tokens.filter { $0.kind == .operator }.count == 8_000)
    }
}
