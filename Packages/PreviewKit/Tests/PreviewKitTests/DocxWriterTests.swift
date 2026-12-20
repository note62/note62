import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ZIPFoundation

@testable import PreviewKit

#if os(macOS)
import AppKit
#endif

/// The Word writer (`DocxWriter`): a pure function of the document, so the parts of the file are read directly.
@Suite struct DocxWriterTests {
    private static let png = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private func package(
        _ blocks: [DocxBlock], images: [String: DocxImage] = [:], language: String = "cs"
    ) -> DocxPackage {
        let package = DocxWriter.package(
            for: DocxDocument(title: "Moje <poznámka> & spol.", language: language, blocks: blocks), images: images,
            date: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(DocxInvariants.violations(in: package.text(of: "word/document.xml") ?? "").isEmpty)
        return package
    }

    private func body(_ blocks: [DocxBlock], images: [String: DocxImage] = [:]) -> String {
        package(blocks, images: images).text(of: "word/document.xml") ?? ""
    }

    private func runs(_ text: String) -> [DocxInline] { [.run(DocxRun(text))] }

    @Test func everyPartIsWellFormedXMLAndTheZipIsValid() throws {
        let document = package(
            [
                .heading(level: 1, runs("Nadpis")),
                .paragraph([.run(DocxRun("odkaz", link: "https://example.com/?a=1&b=2"))], alignment: nil),
                .list(ordered: true, start: 1, items: [DocxListItem(blocks: [.text("jedna")])]),
                .table(DocxTable(rows: [DocxTableRow(isHeader: true, cells: [DocxTableCell(blocks: [.text("A")])])])),
                .paragraph([.picture(DocxPicture(id: "p", alt: "obrázek"))], alignment: nil),
            ], images: ["p": DocxImage(data: Self.png, format: .png, pixelWidth: 1, pixelHeight: 1)])
        for file in document.files where file.name.hasSuffix(".xml") || file.name.hasSuffix(".rels") {
            let parser = XMLParser(data: file.data)
            #expect(parser.parse(), "\(file.name): \(parser.parserError?.localizedDescription ?? "")")
        }
        let archive = try Archive(data: try document.archive(), accessMode: .read)
        let names = archive.map(\.path)
        #expect(names.first == "[Content_Types].xml")
        for name in [
            "_rels/.rels", "word/document.xml", "word/styles.xml", "word/numbering.xml", "word/_rels/document.xml.rels",
            "word/media/image1.png", "docProps/core.xml",
        ] {
            #expect(names.contains(name), "\(name)")
        }
        // every entry reads back with a valid checksum
        for entry in archive { _ = try archive.extract(entry, consumer: { _ in }) }
    }

    @Test func headingsUseTheStylesOfWord() {
        let xml = body((1...6).map { .heading(level: $0, runs("H\($0)")) })
        for level in 1...6 { #expect(xml.contains("<w:pStyle w:val=\"Heading\(level)\"/>")) }
        let styles = package([]).text(of: "word/styles.xml") ?? ""
        for level in 1...6 {
            #expect(styles.contains("w:styleId=\"Heading\(level)\""))
            #expect(styles.contains("<w:outlineLvl w:val=\"\(level - 1)\"/>"))
        }
        for id in ["Normal", "Quote", "Code", "Hyperlink"] { #expect(styles.contains("w:styleId=\"\(id)\"")) }
    }

    @Test func paragraphsRightToLeftAreBidiInTheOrderOfTheSchema() {
        let xml = body([
            .heading(level: 1, runs("כותרת"), rightToLeft: true),
            .paragraph(runs("פסקה"), alignment: .center, rightToLeft: true),
            .list(
                ordered: false, start: 1,
                items: [DocxListItem(blocks: [.paragraph(runs("פריט"), alignment: nil, rightToLeft: true)])]),
            .paragraph(runs("Odstavec"), alignment: nil),
            .table(DocxTable(rows: [DocxTableRow(cells: [DocxTableCell(blocks: [.text("א")])])], rightToLeft: true)),
            .table(DocxTable(rows: [DocxTableRow(cells: [DocxTableCell(blocks: [.text("a")])])])),
        ])
        #expect(xml.contains("<w:tblStyle w:val=\"TableGrid\"/><w:bidiVisual/><w:tblW "))
        #expect(xml.components(separatedBy: "<w:bidiVisual/>").count - 1 == 1)
        #expect(xml.contains("<w:pPr><w:pStyle w:val=\"Heading1\"/><w:bidi/></w:pPr>"))
        #expect(xml.contains("<w:bidi/><w:jc w:val=\"center\"/>"))
        // after the numbering, before the indent
        #expect(xml.contains("</w:numPr><w:bidi/><w:ind "))
        #expect(xml.components(separatedBy: "<w:bidi/>").count - 1 == 3, "a paragraph left to right stays as it was")
    }

    @Test func inlineFormattingHyperlinksAndEscaping() {
        let package = package([
            .paragraph(
                [
                    .run(DocxRun("tučné", bold: true)), .run(DocxRun("kurzíva", italic: true)),
                    .run(DocxRun("pryč", strike: true)), .run(DocxRun("zvýraznění", highlight: true)),
                    .run(DocxRun("kód", code: true)), .run(DocxRun("1", superscript: true)),
                    .run(DocxRun("a < b & \"c\"")), .lineBreak,
                    .run(DocxRun("web", link: "https://example.com/?a=1&b=2")),
                    .run(DocxRun("znovu", link: "https://example.com/?a=1&b=2")),
                ], alignment: nil)
        ])
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("<w:b/><w:bCs/></w:rPr><w:t xml:space=\"preserve\">tučné</w:t>"))
        #expect(xml.contains("<w:i/><w:iCs/></w:rPr><w:t xml:space=\"preserve\">kurzíva</w:t>"))
        #expect(xml.contains("<w:strike/></w:rPr><w:t xml:space=\"preserve\">pryč</w:t>"))
        #expect(xml.contains("<w:highlight w:val=\"yellow\"/>"))
        #expect(xml.contains("<w:rStyle w:val=\"InlineCode\"/>"))
        #expect(xml.contains("<w:vertAlign w:val=\"superscript\"/>"))
        #expect(xml.contains("a &lt; b &amp; &quot;c&quot;"))
        #expect(xml.contains("<w:br/>"))
        // one relationship for an address used twice, with the address escaped
        let relationships = package.text(of: "word/_rels/document.xml.rels") ?? ""
        #expect(relationships.components(separatedBy: "TargetMode=\"External\"").count == 2)
        #expect(relationships.contains("Target=\"https://example.com/?a=1&amp;b=2\""))
        #expect(xml.contains("<w:rStyle w:val=\"Hyperlink\"/>"))
        #expect(
            package.text(of: "docProps/core.xml")?.contains("<dc:title>Moje &lt;poznámka&gt; &amp; spol.</dc:title>")
                == true)
        #expect(package.text(of: "word/styles.xml")?.contains("<w:lang w:val=\"cs\"/>") == true)
    }

    @Test func charactersXMLDoesNotAllowAreDropped() {
        let xml = body([.text("a\u{0}b\u{1B}c\u{FFFE}d\te")])
        #expect(xml.contains("<w:t xml:space=\"preserve\">abcd</w:t><w:tab/><w:t xml:space=\"preserve\">e</w:t>"))
    }

    @Test func orderedAndBulletListsAreRealNumberedListsEvenNested() {
        let nested = DocxBlock.list(
            ordered: false, start: 1, items: [DocxListItem(blocks: [.text("vnořená odrážka")])])
        let xml = body([
            .list(
                ordered: true, start: 3,
                items: [
                    DocxListItem(blocks: [.text("třetí"), nested]),
                    DocxListItem(blocks: [.text("čtvrtá")]),
                ]),
            .list(ordered: false, start: 1, items: [DocxListItem(blocks: [.text("odrážka")])]),
        ])
        // the numbered list is its own numbering with the level 0, the nested one a bullet list of the level 1
        #expect(xml.contains("<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr>"))
        #expect(xml.contains("<w:numPr><w:ilvl w:val=\"1\"/><w:numId w:val=\"2\"/></w:numPr>"))
        #expect(xml.contains("<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"3\"/></w:numPr>"))
        // the text of an item is a centimeter in from its list, a nested list starts at the text of its item
        #expect(xml.contains("<w:ind w:left=\"567\" w:hanging=\"340\"/>"))
        #expect(xml.contains("<w:ind w:left=\"1134\" w:hanging=\"340\"/>"))
        let numbering = package([]).text(of: "word/numbering.xml") ?? ""
        #expect(numbering.contains("<w:numFmt w:val=\"bullet\"/>"))
        #expect(numbering.contains("<w:numFmt w:val=\"decimal\"/>"))
        #expect(numbering.contains("<w:numFmt w:val=\"lowerLetter\"/>"))
        // a list that starts at 3 says so; the others start at 1
        let document =
            package([
                .list(ordered: true, start: 3, items: [DocxListItem(blocks: [.text("a")])]),
                .list(ordered: true, start: 1, items: [DocxListItem(blocks: [.text("b")])]),
            ]).text(of: "word/numbering.xml") ?? ""
        #expect(document.components(separatedBy: "<w:startOverride w:val=\"3\"/>").count == 2)
        // every list says where it starts, or Word goes on counting through the lists that share the numbering
        #expect(document.components(separatedBy: "<w:startOverride").count == 3)
        #expect(document.contains("<w:startOverride w:val=\"1\"/>"))
    }

    @Test func everyNumberedListStartsAnew() {
        let item = DocxListItem(blocks: [.text("a")])
        let nested = DocxBlock.list(ordered: true, start: 1, items: [item])
        let numbering =
            package([
                .list(ordered: true, start: 1, items: [DocxListItem(blocks: [.text("x"), nested]), item]),
                .text("odstavec mezi seznamy"),
                .list(ordered: true, start: 1, items: [DocxListItem(blocks: [.text("y"), nested])]),
            ]).text(of: "word/numbering.xml") ?? ""
        // two lists and two nested lists: four numberings, each with its override of its level
        #expect(numbering.components(separatedBy: "<w:num w:numId=").count == 5)
        #expect(numbering.components(separatedBy: "<w:startOverride w:val=\"1\"/>").count == 5)
        #expect(numbering.contains("<w:lvlOverride w:ilvl=\"1\">"))
    }

    @Test func aCellAlwaysEndsWithAParagraph() {
        let item = DocxListItem(blocks: [.text("a"), .table(Self.small)])
        let cells = [
            DocxTableCell(blocks: [.list(ordered: false, start: 1, items: [item])]),
            DocxTableCell(blocks: [.quote([])]),
            DocxTableCell(blocks: [.quote([.table(Self.small)])]),
            DocxTableCell(blocks: [.callout(color: "red", title: [], blocks: [.table(Self.small)])]),
            DocxTableCell(blocks: []),
        ]
        let xml = body([.table(DocxTable(rows: [DocxTableRow(cells: cells)]))])
        #expect(xml.components(separatedBy: "<w:tc>").count == 9)
        #expect(DocxInvariants.violations(in: xml).isEmpty)
    }

    @Test func aPictureOfAnyNumbersHasAFiniteSizeWithinThePage() {
        let image = DocxImage(data: Self.png, format: .png, pixelWidth: 4, pixelHeight: 8_000)
        let numbers: [Double?] = [nil, 0, -5, .infinity, -.infinity, .nan, 1e308, 1e15, 300]
        var pictures: [DocxBlock] = []
        for width in numbers {
            for height in numbers {
                pictures.append(
                    .paragraph([.picture(DocxPicture(id: "a", width: width, height: height))], alignment: nil))
            }
        }
        let xml = body(pictures, images: ["a": image])
        #expect(xml.components(separatedBy: "<wp:extent ").count == 82)
        for match in xml.components(separatedBy: "<wp:extent cx=\"").dropFirst() {
            let cx = Int(match.prefix { $0.isNumber }) ?? 0
            let cy = Int(match.drop { $0 != "y" }.dropFirst(3).prefix { $0.isNumber }) ?? 0
            #expect(cx >= 1 && cx <= 9_638 * 635)
            #expect(cy >= 1 && cy <= 900 * 9_525)
        }
    }

    @Test func theNoticeOfACutBodyIsWrittenOnceAndTheOneOfThePicturesStaysWhenTheBodyIsFull() {
        var limits = DocxLimits()
        limits.maxBodyBytes = 1_500
        limits.truncationNotice = "CUT-NOTICE"
        limits.imageNotice = "PICTURE-NOTICE"
        let blocks = (0..<100).map { DocxBlock.text("odstavec \($0)") }
        // cut by the limit of the body and by the reading of the page: one notice, then the one of the pictures
        let package = DocxWriter.package(
            for: DocxDocument(title: "t", blocks: blocks, truncated: true, imagesOmitted: true), limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.components(separatedBy: "CUT-NOTICE").count == 2)
        #expect(xml.components(separatedBy: "PICTURE-NOTICE").count == 2)
        let cut = xml.range(of: "CUT-NOTICE")?.lowerBound
        let pictures = xml.range(of: "PICTURE-NOTICE")?.lowerBound
        #expect(cut != nil && pictures != nil && cut! < pictures!)
        #expect(DocxInvariants.violations(in: xml).isEmpty)
        // nothing cut: no notice of the cut text
        let whole = DocxWriter.package(
            for: DocxDocument(title: "t", blocks: [.text("a")], imagesOmitted: true), limits: limits)
        let wholeXml = whole.text(of: "word/document.xml") ?? ""
        #expect(!wholeXml.contains("CUT-NOTICE") && wholeXml.contains("PICTURE-NOTICE"))
    }

    @Test func theMarkupOfATableCountsTowardTheBodyLimit() {
        var limits = DocxLimits()
        limits.maxBodyBytes = 5_000
        limits.truncationNotice = "CUT-NOTICE"
        let empty = DocxTableCell(blocks: [])
        let rows = (0..<100).map { _ in DocxTableRow(cells: [empty, empty, empty]) }
        let package = DocxWriter.package(
            for: DocxDocument(title: "t", blocks: [.table(DocxTable(rows: rows))]), limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("CUT-NOTICE"))
        #expect(xml.components(separatedBy: "<w:tr>").count - 1 < 100)
        #expect(xml.utf8.count < 3 * limits.maxBodyBytes)
        #expect(DocxInvariants.violations(in: xml).isEmpty)
    }

    @Test func oneHugeParagraphIsCutAtTheBodyLimitWithANotice() {
        var limits = DocxLimits()
        limits.maxBodyBytes = 1_000
        limits.truncationNotice = "CUT-NOTICE"
        let text = String(repeating: "&", count: 10_000)
        let package = DocxWriter.package(for: DocxDocument(title: "t", blocks: [.text(text)]), limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("CUT-NOTICE"))
        #expect(xml.utf8.count < 10 * limits.maxBodyBytes, "\(xml.utf8.count)")
        #expect(DocxInvariants.violations(in: xml).isEmpty)
    }

    @Test func twoTablesInAListItemStaySeparate() {
        let small = DocxTable(rows: [DocxTableRow(cells: [DocxTableCell(blocks: [.text("x")])])])
        let item = DocxListItem(blocks: [.text("a"), .table(small), .table(small)])
        let xml = body([.list(ordered: false, start: 1, items: [item])])
        #expect(!xml.contains("</w:tbl><w:tbl>"))
        #expect(xml.components(separatedBy: "<w:tbl>").count - 1 == 2)
    }

    @Test func aTableAfterTheBodyLimitIsNotWrittenWithoutARow() {
        var limits = DocxLimits()
        limits.maxBodyBytes = 1_500
        let small = DocxTable(rows: [DocxTableRow(cells: [DocxTableCell(blocks: [.text("x")])])])
        let items = (0..<40).map { DocxListItem(blocks: [.text("položka \($0)"), .table(small)]) }
        let package = DocxWriter.package(
            for: DocxDocument(title: "t", blocks: [.list(ordered: false, start: 1, items: items)]), limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("too large to export"))
        #expect(DocxInvariants.violations(in: xml).isEmpty)
    }

    @Test func aListStartsWhereWordAllowsIt() {
        let item = DocxListItem(blocks: [.text("a")])
        let numbering =
            package([
                .list(ordered: true, start: 2_000_000_000, items: [item]),
                .list(ordered: true, start: -7, items: [item]),
            ]).text(of: "word/numbering.xml") ?? ""
        #expect(numbering.contains("<w:startOverride w:val=\"32767\"/>"))
        #expect(numbering.contains("<w:startOverride w:val=\"0\"/>"))
        #expect(!numbering.contains("2000000000") && !numbering.contains("-7"))
    }

    @Test func aTableCannotGrowPastTheLimits() {
        // a colspan of two billion: the grid stays at the limit and nothing is allocated for the rest
        var limits = DocxLimits()
        limits.maxColumns = 8
        limits.maxRows = 3
        let wide = DocxTableCell(blocks: [.text("x")], columnSpan: 2_000_000_000)
        let rows = (0..<10).map { _ in DocxTableRow(cells: [wide, wide]) }
        let package = DocxWriter.package(
            for: DocxDocument(title: "t", blocks: [.table(DocxTable(rows: rows))]), limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.components(separatedBy: "<w:gridCol ").count - 1 == 8)
        #expect(xml.components(separatedBy: "<w:tr>").count - 1 == 3)
        #expect(xml.contains("too large to export"))
        #expect(DocxInvariants.violations(in: xml).isEmpty)
    }

    @Test func theBodyStopsAtItsSizeLimit() {
        var limits = DocxLimits()
        limits.maxBodyBytes = 5_000
        let blocks = (0..<2_000).map { DocxBlock.text("odstavec \($0)") }
        let package = DocxWriter.package(for: DocxDocument(title: "t", blocks: blocks), limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.utf8.count < 20_000)
        #expect(xml.contains("too large to export"))
        #expect(DocxInvariants.violations(in: xml).isEmpty)
    }

    @Test func theFileStopsAtItsSizeLimit() {
        var limits = DocxLimits()
        limits.maxPackageBytes = 1_000
        let package = DocxWriter.package(for: DocxDocument(title: "t", blocks: [.text("a")]), limits: limits)
        #expect(throws: DocxWriter.WriteError.self) { try package.archive() }
    }

    @Test func aTableWithoutRowsIsNotWrittenAndNeighborTablesAreParted() {
        let empty = DocxTable(rows: [])
        let xml = body([
            .table(empty), .table(Self.small), .table(Self.small),
            .list(
                ordered: false, start: 1,
                items: [
                    DocxListItem(blocks: [.table(Self.small)])
                ]), .table(Self.small),
        ])
        #expect(xml.components(separatedBy: "<w:tbl>").count == 5)
        #expect(!xml.contains("</w:tbl><w:tbl>"))
        #expect(DocxInvariants.violations(in: xml).isEmpty)
    }

    private static let small = DocxTable(rows: [DocxTableRow(cells: [DocxTableCell(blocks: [.text("x")])])])

    @Test func tasksHaveNoBulletButTheirOwnNumbering() {
        let xml = body([
            .list(
                ordered: false, start: 1,
                items: [
                    DocxListItem(isTask: true, blocks: [.text("\u{2610} úkol")]),
                    DocxListItem(isTask: false, blocks: [.text("odrážka")]),
                ])
        ])
        let numbering =
            package([
                .list(ordered: false, start: 1, items: [DocxListItem(isTask: true, blocks: [.text("x")])])
            ]).text(of: "word/numbering.xml") ?? ""
        #expect(xml.contains("<w:numId w:val=\"2\"/>"), "the task has the numbering without a marker")
        #expect(xml.contains("<w:numId w:val=\"1\"/>"))
        #expect(numbering.contains("<w:numFmt w:val=\"none\"/>"))
        #expect(xml.contains("\u{2610} úkol"))
    }

    @Test func aTableHasAHeaderRowAlignmentAndTheWidthsOfThePreview() {
        let header = DocxTableRow(
            isHeader: true,
            cells: [
                DocxTableCell(blocks: [.text("A")], alignment: .left, isHeader: true),
                DocxTableCell(blocks: [.text("B")], alignment: .right, isHeader: true),
            ])
        let row = DocxTableRow(
            cells: [
                DocxTableCell(blocks: [.text("1")], alignment: .left),
                DocxTableCell(blocks: [.text("2")], alignment: .right),
            ])
        let xml = body([.table(DocxTable(columnWidths: [25, 75], rows: [header, row]))])
        #expect(xml.contains("<w:tblStyle w:val=\"TableGrid\"/>"))
        #expect(xml.contains("<w:tblHeader/>"))
        #expect(xml.contains("<w:tblLayout w:type=\"fixed\"/>"))
        // 25 % and 75 % of the text width of the page
        #expect(xml.contains("<w:gridCol w:w=\"2410\"/><w:gridCol w:w=\"7228\"/>"), "\(xml.prefix(900))")
        #expect(xml.contains("<w:jc w:val=\"right\"/>"))
        #expect(xml.components(separatedBy: "<w:tr>").count == 3)
        // the header is bold, the body is not
        #expect(xml.contains("<w:b/><w:bCs/></w:rPr><w:t xml:space=\"preserve\">B</w:t>"))
        #expect(!xml.contains("<w:b/><w:bCs/></w:rPr><w:t xml:space=\"preserve\">2</w:t>"))
        // the body ends with a paragraph after the table
        #expect(xml.hasSuffix("</w:tbl><w:p/>" + "<w:sectPr>" + sectionTail))
    }

    private var sectionTail: String {
        "<w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1134\" w:right=\"1134\" w:bottom=\"1134\" w:left=\"1134\" "
            + "w:header=\"709\" w:footer=\"709\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>"
    }

    @Test func aPictureIsInTheFileOnceAndRespectsItsWidth() {
        let image = DocxImage(data: Self.png, format: .png, pixelWidth: 400, pixelHeight: 200)
        let picture = DocxPicture(id: "a", width: 300, alt: "Popis")
        let document = package(
            [
                .paragraph([.picture(picture)], alignment: nil),
                .paragraph([.picture(picture)], alignment: nil),
                .paragraph([.picture(DocxPicture(id: "a", width: 4000))], alignment: nil),
                .paragraph([.picture(DocxPicture(id: "missing", alt: "chybí"))], alignment: nil),
            ], images: ["a": image])
        let xml = document.text(of: "word/document.xml") ?? ""
        // 300 px wide, half as high: 96 dpi is 9525 EMU per pixel
        #expect(xml.contains("<wp:extent cx=\"2857500\" cy=\"1428750\"/>"))
        // a wider picture than the text is scaled down to the width of the text (9638 twips)
        #expect(xml.contains("<wp:extent cx=\"\(9638 * 635)\" cy=\"\(9638 * 635 / 2)\"/>"))
        #expect(xml.contains("descr=\"Popis\""))
        #expect(document.files.filter { $0.name.hasPrefix("word/media/") }.count == 1)
        #expect(document.text(of: "[Content_Types].xml")?.contains("Extension=\"png\"") == true)
        // a picture that is not there leaves its description
        #expect(xml.contains(">chybí</w:t>"))
    }

    @Test func quotesCalloutsCodeAndRules() {
        let xml = body([
            .quote([.text("citace"), .quote([.text("vnořená")])]),
            .callout(color: "orange", title: runs("Pozor"), blocks: [.text("obsah")]),
            .code("řádek 1\n\tvcelku\n\nřádek 4\n"),
            .rule,
        ])
        #expect(xml.contains("<w:pStyle w:val=\"Quote\"/>"))
        #expect(xml.contains("<w:ind w:left=\"567\"/>"))
        #expect(xml.contains("<w:ind w:left=\"1134\"/>"), "a quote in a quote is shifted again")
        #expect(xml.contains("w:color=\"EA580C\""))
        #expect(xml.contains("<w:b/><w:bCs/></w:rPr><w:t xml:space=\"preserve\">Pozor</w:t>"))
        // one paragraph for every line of code, the empty one included
        #expect(xml.components(separatedBy: "<w:pStyle w:val=\"Code\"/>").count == 5)
        #expect(xml.contains("<w:tab/>"))
        #expect(xml.contains("<w:pBdr><w:bottom"))
    }

    #if os(macOS)
    /// What opens the file at all: the system reader of Word documents takes it without an error.
    @Test func theSystemReadsTheFile() throws {
        let image = DocxImage(data: Self.png, format: .png, pixelWidth: 1, pixelHeight: 1)
        let data = try DocxWriter.data(
            for: DocxDocument(
                title: "Test", language: "cs",
                blocks: [
                    .heading(level: 1, runs("Nadpis")), .text("Odstavec s textem."),
                    .list(ordered: true, start: 1, items: [DocxListItem(blocks: [.text("první")])]),
                    .table(
                        DocxTable(rows: [DocxTableRow(isHeader: true, cells: [DocxTableCell(blocks: [.text("Buňka")])])]
                        )),
                    .paragraph([.picture(DocxPicture(id: "p"))], alignment: nil),
                ]), images: ["p": image])
        let text = try NSAttributedString(
            data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil
        )
        #expect(text.string.contains("Nadpis"))
        #expect(text.string.contains("Odstavec s textem."))
        #expect(text.string.contains("první"))
        #expect(text.string.contains("Buňka"))
    }
    #endif
}

/// Pictures of files as the Word writer takes them (no page, no window).
@Suite struct DocxImageFileTests {
    /// A JPEG of 8 x 4 pixels that says it is to be turned by 90 degrees.
    private func turnedJPEG() throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try #require(
            CGContext(
                data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test func aTurnedPhotographStaysAJPEGAndIsTurned() throws {
        let image = try #require(PreviewExporter.docxImage(from: try turnedJPEG()))
        #expect(image.format == .jpeg)
        #expect(image.pixelWidth == 4 && image.pixelHeight == 8)
    }

    @Test func aFileThatIsNotAFileIsNotRead() throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-fifo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vault) }
        #expect(mkfifo(vault.appendingPathComponent("pipe.png").path, 0o600) == 0)
        // a named pipe would block the read for ever: it is refused before it is opened
        #expect(PreviewExporter.vaultFile("note62://vault/pipe.png", root: vault) == nil)
    }

    @Test func aNoteTooLargeToWriteHasAMessageOfItsOwn() {
        #expect(PreviewExportError.tooLarge.errorDescription?.isEmpty == false)
        #expect(PreviewExportError.printFailed.errorDescription == nil)
    }
}
