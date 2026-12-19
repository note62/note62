import Testing

@testable import MarkdownKit

/// JSON and YAML trees, errors with a line, formatting of JSON and the HTML of the preview (#832).
@Suite struct DataTreeTests {
    private let labels = DataTreeLabels(
        syntaxError: { "Error on line \($0.line): \($0.message)" }, more: { "… and \($0) more" },
        document: { "Document \($0)" })

    // MARK: JSON

    @Test func jsonKeepsOrderOfKeysAndTextOfNumbers() throws {
        let value = try DataTree.parseJSON(#"{"b": 1.50, "a": [true, null, "x\u00e9\n"], "b2": -0.5e+3}"#)
        #expect(
            value
                == .object([
                    .init(key: "b", value: .number("1.50")),
                    .init(key: "a", value: .array([.bool(true), .null, .string("xé\n")])),
                    .init(key: "b2", value: .number("-0.5e+3")),
                ]))
    }

    @Test func jsonDecodesSurrogatePairs() throws {
        #expect(try DataTree.parseJSON(#""\ud83d\ude00""#) == .string("😀"))
    }

    @Test func jsonErrorHasLineOfTheProblem() {
        let text = "{\n  \"a\": 1,\n  \"b\": ,\n  \"c\": 3\n}\n"
        let error = #expect(throws: DataSyntaxError.self) { try DataTree.parseJSON(text) }
        #expect(error?.line == 3)
    }

    @Test func jsonRejectsWhatIsNotJSON() {
        let invalid = [
            "", "{", "[1,]", "{\"a\":1,}", "01", "1.", "'a'", "{\"a\" 1}", "[1] x", "\"a\nb\"", "[\"\\x\"]", "nul",
        ]
        for text in invalid {
            #expect(throws: DataSyntaxError.self, "\(text)") { try DataTree.parseJSON(text) }
        }
    }

    @Test func unterminatedStringReportsItsLine() {
        let error = #expect(throws: DataSyntaxError.self) { try DataTree.parseJSON("[\n\"abc") }
        #expect(error?.line == 2)
    }

    @Test func deepNestingIsAnErrorNotACrash() {
        let text = String(repeating: "[", count: 5000)
        #expect(throws: DataSyntaxError.self) { try DataTree.parseJSON(text) }
    }

    // MARK: YAML

    @Test func yamlKeepsOrderAndTypes() throws {
        let documents = try DataTree.parseYAML(
            "name: Note\nversion: 2\nratio: 1.5\nok: true\nnothing: null\nlist:\n  - a\n  - b\n")
        #expect(
            documents.map(\.value) == [
                .object([
                    .init(key: "name", value: .string("Note")),
                    .init(key: "version", value: .number("2")),
                    .init(key: "ratio", value: .number("1.5")),
                    .init(key: "ok", value: .bool(true)),
                    .init(key: "nothing", value: .null),
                    .init(key: "list", value: .array([.string("a"), .string("b")])),
                ])
            ])
    }

    @Test func yamlWithSeveralDocumentsGivesEachOne() throws {
        let documents = try DataTree.parseYAML("---\na: 1\n---\n- x\n- y\n---\nplain\n")
        #expect(documents.count == 3)
        #expect(documents[1].value == .array([.string("x"), .string("y")]))
        #expect(documents[2].value == .string("plain"))
        #expect(documents.map(\.line) == [1, 3, 6])  // where the content of each starts
    }

    @Test func yamlErrorHasLine() {
        let error = #expect(throws: DataSyntaxError.self) { try DataTree.parseYAML("a: 1\nb: [1, 2\nc: 3\n") }
        #expect((error?.line ?? 0) >= 2)
    }

    @Test func yamlAliasIsShownByName() throws {
        let documents = try DataTree.parseYAML("base: &b 1\ncopy: *b\n")
        // the composer expands the alias
        let expected = DataValue.object([
            .init(key: "base", value: .number("1")), .init(key: "copy", value: .number("1")),
        ])
        #expect(documents.first?.value == expected)
    }

    @Test func yamlAliasesOfAliasesDoNotGrowWithoutLimit() throws {
        var text = "l0: &l0 [x, x, x, x, x, x, x, x, x, x]\n"
        for level in 1..<10 {
            let items = Array(repeating: "*l\(level - 1)", count: 10).joined(separator: ", ")
            text += "l\(level): &l\(level) [\(items)]\n"
        }
        #expect(try DataTree.parseYAML(text).count == 1)
    }

    // MARK: Format

    @Test func formatIndentsByTwoSpacesAndKeepsEverythingElse() throws {
        let text = "{\"b\":[1,2,{}],\"a\":{\"x\":\"a, b: {c}\",\"n\":1.50},\"e\":[]}\n"
        let expected = """
            {
              "b": [
                1,
                2,
                {}
              ],
              "a": {
                "x": "a, b: {c}",
                "n": 1.50
              },
              "e": []
            }

            """
        #expect(try JSONFormat.format(text) == expected)
    }

    @Test func formatKeepsEscapesAndMissingFinalNewline() throws {
        let text = #"{"k":"\u00e9\"\\ \/"}"#
        #expect(try JSONFormat.format(text) == "{\n  \"k\": \"\\u00e9\\\"\\\\ \\/\"\n}")
    }

    @Test func formatIsStable() throws {
        let once = try JSONFormat.format("[1,{\"a\":[]},\"s\"]")
        #expect(try JSONFormat.format(once) == once)
    }

    @Test func formatRefusesInvalidJSONAndReportsTheLine() {
        let error = #expect(throws: DataSyntaxError.self) { try JSONFormat.format("{\n\"a\": 1\n\"b\": 2}") }
        #expect(error?.line == 3)
    }

    // MARK: HTML of the preview

    @Test func treeCollapsesDeepLevelsAndEscapesText() throws {
        let value = try DataTree.parseJSON(#"{"a":{"b":{"c":{"d":"<b>&"}}}}"#)
        let html = DataTreeHTML.tree(of: value, labels: labels)
        #expect(html.components(separatedBy: "<details open").count - 1 == 2)  // the first two levels are open
        #expect(html.components(separatedBy: "<details").count - 1 == 4)
        #expect(html.contains("&lt;b&gt;&amp;"))
        #expect(!html.contains("\n\n"))
    }

    @Test func treeCarriesTheLinesOfTheFile() {
        let html = DataTreeHTML.tree(of: .number("1"), lines: 0..<4, labels: labels)
        #expect(html.contains("data-line=\"0\" data-line-end=\"4\""))
    }

    @Test func everyReasonOfAJSONErrorHasAnEnglishText() {
        let errors = ["{", "[1] x", "[x]", "tru", "{1:2}", "{\"a\" 1}", "[1 2]", "-", "\"a\u{1}\"", "\"a", "\"\\q\""]
        for text in errors {
            let error = #expect(throws: DataSyntaxError.self) { try DataTree.parseJSON(text) }
            #expect(error?.message.isEmpty == false, "\(text)")
        }
    }

    @Test func treeCutsLongContainersAndStrings() {
        let items = (0..<250).map { DataValue.number(String($0)) }
        let html = DataTreeHTML.tree(of: .array([.string(String(repeating: "x", count: 1000))] + items), labels: labels)
        #expect(html.contains("… and 151 more"))
        #expect(html.contains("…”"))
        #expect(!html.contains(String(repeating: "x", count: 300)))
    }

    @Test func treeHasALimitOfRowsForTheWholeFile() {
        let rows = DataValue.array((0..<100).map { _ in DataValue.array((0..<100).map { _ in DataValue.number("1") }) })
        let html = DataTreeHTML.tree(of: rows, labels: labels)
        #expect(html.components(separatedBy: "\n").count < DataTreeHTML.maxRows + 300)
    }

    @Test func severalDocumentsShareTheLimitOfRows() {
        let big = DataValue.array((0..<100).map { _ in DataValue.array((0..<100).map { _ in DataValue.number("1") }) })
        let documents = (0..<3).map { DataTree.Document(value: big, line: $0 * 10) }
        let html = DataTreeHTML.documents(documents, lineCount: 30, labels: labels)
        #expect(html.components(separatedBy: "\n").count < DataTreeHTML.maxRows + 400)
        #expect(html.contains("… and 2 more"))
    }

    @Test func stringWithLineBreaksStaysInOneRow() {
        let html = DataTreeHTML.tree(of: .object([.init(key: "k\n\nk", value: .string("a\n\nb"))]), labels: labels)
        #expect(!html.contains("\n\n"))
    }

    @Test func severalDocumentsGetHeadings() {
        let documents = [DataTree.Document(value: .number("1"), line: 0), .init(value: .number("2"), line: 3)]
        let html = DataTreeHTML.documents(documents, lineCount: 5, labels: labels)
        #expect(html.contains("Document 1"))
        #expect(html.contains("Document 2"))
        // every document carries the lines of the file that it comes from
        #expect(html.contains("data-line=\"0\" data-line-end=\"3\""))
        #expect(html.contains("data-line=\"3\" data-line-end=\"5\""))
    }

    @Test func errorStripShowsLineAndMessage() {
        let html = DataTreeHTML.errorStrip(DataSyntaxError(line: 7, reason: .parser("Bad <value>")), labels: labels)
        #expect(html.contains("Error on line 7: Bad &lt;value&gt;"))
    }
}
