import Testing

@testable import MarkdownKit

/// The colored source of a data file that is not shown as a tree (#876).
@Suite struct DataSourceHTMLTests {
    private func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }

    @Test func everyLineKeepsItsLeadingSpaces() throws {
        let source = "{\n  \"a\": {\n    \"b\": [\n      1,\n        2\n    ]\n  }\n}\n"
        let html = try #require(DataTreeHTML.source(source, language: .json, firstLine: 0))
        let body = try #require(html.split(separator: "<code>").last?.split(separator: "</code>").first)
        #expect(plain(String(body)) == String(source.dropLast()))
        #expect(html.contains("data-line=\"0\" data-line-end=\"8\""))
    }

    @Test func jsonTokensGetTheirOwnColors() throws {
        let source = "{\"k\": [\"s\", -1.5e3, true, null]}"
        let html = try #require(DataTreeHTML.source(source, language: .json, firstLine: 2))
        #expect(html.contains("<span style=\"color:var(--n62-text);font-weight:600;\">&quot;k&quot;</span>"))
        #expect(html.contains("<span style=\"color:var(--n62-accent);\">&quot;s&quot;</span>"))
        #expect(html.contains("<span style=\"color:var(--n62-danger);\">-1.5e3</span>"))
        #expect(html.contains("font-weight:600;\">true</span>"))
        #expect(html.contains("font-weight:600;\">null</span>"))
        #expect(html.contains("data-line=\"2\" data-line-end=\"3\""))
    }

    @Test func htmlInTheSourceIsEscaped() throws {
        let html = try #require(DataTreeHTML.source("{\"a\": \"</pre><b>&\"}", language: .json, firstLine: 0))
        #expect(!html.contains("<b>"))
        #expect(html.components(separatedBy: "</pre>").count == 2)
        #expect(html.contains("&lt;/pre&gt;&lt;b&gt;&amp;"))
    }

    @Test func lineSeparatorsInAStringAreMarksNotLineBreaks() throws {
        let source = "{\n  \"a\": \"x\u{2028}y\u{2029}z\u{85}w\"\n}\n"
        let html = try #require(DataTreeHTML.source(source, language: .json, firstLine: 0))
        #expect(!html.contains("\u{2028}") && !html.contains("\u{2029}") && !html.contains("\u{85}"))
        #expect(plain(html).contains("x⏎y⏎z⏎w"))
    }

    @Test func aWindowsFileHasNoCarriageReturnsLeft() throws {
        let html = try #require(DataTreeHTML.source("{\r\n  \"a\": 1\r\n}\r\n", language: .json, firstLine: 0))
        #expect(!html.contains("\r"))
        #expect(html.contains("data-line-end=\"3\""))
    }

    @Test func yamlKeysCommentsAndValuesAreColored() throws {
        let source = "# top\nroot:\n  - name: \"a\" # why\n    size: 12\n    on: true\n"
        let html = try #require(DataTreeHTML.source(source, language: .yaml, firstLine: 0))
        #expect(html.contains("font-style:italic;\"># top</span>"))
        #expect(html.contains("font-weight:600;\">name</span>:"))
        #expect(html.contains("color:var(--n62-accent);\">&quot;a&quot;</span>"))
        #expect(html.contains("font-style:italic;\"># why</span>"))
        #expect(html.contains("color:var(--n62-danger);\">12</span>"))
        #expect(html.contains("font-weight:600;\">true</span>"))
        #expect(plain(html).contains("  - name: \"a\" # why\n    size: 12"))
    }

    @Test func aSourceOverTheLimitIsNotColored() {
        let big = String(repeating: "1,", count: DataTreeHTML.maxColoredBytes / 2 + 1)
        #expect(DataTreeHTML.source(big, language: .json, firstLine: 0) == nil)
    }

    @Test func theLimitOfTheTreeIsFiveMebibytes() {
        #expect(DataTreeHTML.maxBytes == 5 * 1024 * 1024)
    }
}
