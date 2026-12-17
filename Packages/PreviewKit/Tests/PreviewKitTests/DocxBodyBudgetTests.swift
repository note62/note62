import Foundation
import Testing

@testable import PreviewKit

/// One long line of any kind of block is cut at the budget of the body (`DocxLimits.maxBodyBytes`), with the notice.
@Suite struct DocxBodyBudgetTests {
    private static let budget = 1_000
    private static let longLine = String(repeating: "x", count: 5_000)

    private func export(_ blocks: [DocxBlock]) -> String {
        var limits = DocxLimits()
        limits.maxBodyBytes = Self.budget
        limits.truncationNotice = "CUT-NOTICE"
        let package = DocxWriter.package(for: DocxDocument(title: "t", blocks: blocks), limits: limits)
        return package.text(of: "word/document.xml") ?? ""
    }

    private func expectCut(_ blocks: [DocxBlock], sourceLocation: SourceLocation = #_sourceLocation) {
        let xml = export(blocks)
        #expect(xml.contains("CUT-NOTICE"), sourceLocation: sourceLocation)
        #expect(xml.components(separatedBy: "CUT-NOTICE").count == 2, sourceLocation: sourceLocation)
        // the rest of the line is not in the document (the markup around it is small)
        #expect(xml.utf8.count < 3 * Self.budget, "\(xml.utf8.count)", sourceLocation: sourceLocation)
        #expect(DocxInvariants.violations(in: xml).isEmpty, sourceLocation: sourceLocation)
    }

    @Test func aLongLineOfCodeIsCut() {
        expectCut([.code(Self.longLine)])
    }

    @Test func aLongSecondLineOfCodeIsCutAndTheLinesAfterItAreLeftOut() {
        let xml = export([.code("short\n" + Self.longLine + "\nafter-the-cut")])
        #expect(xml.contains("short"))
        #expect(xml.contains("CUT-NOTICE"))
        #expect(!xml.contains("after-the-cut"))
        #expect(xml.utf8.count < 3 * Self.budget)
        #expect(DocxInvariants.violations(in: xml).isEmpty)
    }

    @Test func manyLinesOfCodeAreCut() {
        expectCut([.code((0..<2_000).map { "line \($0)" }.joined(separator: "\n"))])
    }

    @Test func aLongLineInAQuoteIsCut() {
        expectCut([.quote([.code(Self.longLine)])])
        expectCut([.quote([.text(Self.longLine)])])
    }

    @Test func aLongLineInACalloutIsCut() {
        expectCut([.callout(color: "blue", title: [], blocks: [.code(Self.longLine)])])
        expectCut([.callout(color: "blue", title: [DocxInline.run(DocxRun(Self.longLine))], blocks: [])])
    }

    @Test func aLongLineInACellOfATableIsCut() {
        let cell = DocxTableCell(blocks: [.code(Self.longLine)])
        expectCut([.table(DocxTable(rows: [DocxTableRow(cells: [cell])]))])
        let text = DocxTableCell(blocks: [.text(Self.longLine)])
        expectCut([.table(DocxTable(rows: [DocxTableRow(cells: [text])]))])
    }

    @Test func aLongLineOfCodeInAListItemIsCut() {
        let item = DocxListItem(blocks: [.text("a"), .code(Self.longLine)])
        expectCut([.list(ordered: false, start: 1, items: [item])])
    }

    @Test func codeThatFitsIsNotCutAndHasNoNotice() {
        let xml = export([.code("let a = 1\nlet b = 2")])
        #expect(xml.contains("let a = 1") && xml.contains("let b = 2"))
        #expect(!xml.contains("CUT-NOTICE"))
    }
}
