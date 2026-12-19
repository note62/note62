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

    @Test func anyOtherErrorHasALine() {
        let error = DataXML.syntaxError(in: "<a>\n<b x=1/>\n</a>")
        #expect(error?.line == 2)
        #expect(error?.message.isEmpty == false)
    }
}
