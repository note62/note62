import Testing

@testable import MarkdownKit

/// The syntax check of an XML file (#832): the line of the error and its kind.
@Suite struct DataXMLTests {
    @Test func aWellFormedFileHasNoError() {
        #expect(DataXML.syntaxError(in: "<?xml version=\"1.0\"?>\n<a>\n  <b x=\"1\">text</b>\n</a>\n") == nil)
        #expect(DataXML.syntaxError(in: "<!-- c -->\n<a/>") == nil)
    }

    @Test func aMismatchedClosingTagIsReportedOnItsLine() {
        let error = DataXML.syntaxError(in: "<a>\n  <b>\n  </c>\n</a>\n")
        #expect(error?.line == 3)
        #expect(error?.reason == .xmlTagMismatch)
    }

    @Test func aFileThatEndsInsideAnElementIsReported() {
        let error = DataXML.syntaxError(in: "<a>\n  <b>text</b>\n")
        #expect(error?.reason == .xmlDocumentEnd)
        #expect((error?.line ?? 0) >= 2)
    }

    @Test func anEmptyFileHasNoRootElement() {
        let error = DataXML.syntaxError(in: "")
        #expect(error?.line == 1)
        #expect(error?.reason == .xmlNoRoot)
    }

    @Test func contentAfterTheRootIsReportedOnItsLine() {
        let error = DataXML.syntaxError(in: "<a/>\n<b/>\n")
        #expect(error?.line == 2)
        #expect(error?.reason == .xmlDocumentEnd)
    }

    @Test func theColoredSourceKeepsTheTextAndItsLinesInAPre() {
        let html = DataXMLHTML.source("<a x=\"1 > 0\">\n\n  t &amp; <!-- c -->\n</a>\n", lineCount: 4, firstLine: 0)
        #expect(html.hasPrefix("<pre class=\"n62-data-xml\" data-line=\"0\""))
        #expect(html.hasSuffix("</code></pre>"))
        #expect(!html.contains("data-fence"))
        #expect(html.contains("data-line-end=\"4\""))
        #expect(html.contains("\n\n  t &amp;amp; "))
        #expect(html.contains("var(--n62-danger);\">\"1 &gt; 0\"</span>"))
        #expect(html.contains("var(--n62-text-muted);\">&lt;!-- c --&gt;</span>"))
    }

    @Test func theColoredSourceIsEscapedAndSurvivesBrokenMarkup() {
        let html = DataXMLHTML.source("<a <script>alert(1)</script>", lineCount: 1, firstLine: 0)
        #expect(!html.contains("<script"))
        _ = DataXMLHTML.source("<!-- open", lineCount: 1, firstLine: 0)
        _ = DataXMLHTML.source("<a b=\"x", lineCount: 1, firstLine: 0)
    }

    @Test func anyOtherErrorHasALine() {
        let error = DataXML.syntaxError(in: "<a>\n<b x=1/>\n</a>")
        // Darwin reports line 2 (where the attribute is). The parser of swift-corelibs (Linux) reports the line of the
        // position the tokenizer has read to when it calls back, which here is the next line: the error is the same,
        // the line is at most one later. Tag mismatches and content after the root are exact on both.
        #expect([2, 3].contains(error?.line))
        #expect(error?.message.isEmpty == false)
    }
}
