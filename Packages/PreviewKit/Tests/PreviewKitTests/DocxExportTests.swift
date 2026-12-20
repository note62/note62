import Foundation
import Testing
import ZIPFoundation

@testable import PreviewKit

#if os(macOS)
import AppKit

/// The Word export of the page: the note is rendered, read into the model and written (docs/04, "Export a tisk").
@Suite(.serialized, .timeLimit(.minutes(3))) @MainActor struct DocxExportTests {
    private func makeVault() throws -> URL {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-docx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        try PageHarness.png.write(to: vault.appendingPathComponent("attachments/pic.png"))
        return vault
    }

    private func exporter(
        vault: URL?, environment: PreviewEnvironment = PreviewEnvironment()
    ) -> PreviewExporter {
        let theme = PreviewTheme(css: ":root { --n62-background: #ffffff; --n62-text: #111111; color-scheme: light; }")
        return PreviewExporter(vaultRoot: vault, environment: environment, theme: theme, colorScheme: .light)
    }

    private func export(
        _ text: String, vault: URL? = nil, environment: PreviewEnvironment = PreviewEnvironment(),
        limits: DocxLimits = DocxLimits()
    ) async throws -> DocxPackage {
        let exporter = exporter(vault: vault, environment: environment)
        exporter.docxLimits = limits
        try await exporter.load(text: text, notePath: "N.md")
        let data = try await exporter.docx(title: "Poznámka")
        let archive = try Archive(data: data, accessMode: .read)
        var files: [(name: String, data: Data)] = []
        for entry in archive {
            var content = Data()
            _ = try archive.extract(entry) { content.append($0) }
            files.append((entry.path, content))
        }
        let package = DocxPackage(files: files, created: Date())
        #expect(DocxInvariants.violations(in: package.text(of: "word/document.xml") ?? "").isEmpty)
        return package
    }

    @Test func aNoteBecomesStylesListsATableAndLinks() async throws {
        let text = """
            ---
            title: Skryté
            ---
            # Nadpis 1

            ## Nadpis 2

            Text **tučný** *kurz* ~~přeškr~~ ==zvýraz== `kód` [odkaz](https://example.com) [[Jina|alias]] a $x^2$.

            - a
              - b
                1. c
            - [ ] úkol !!
            - [x] hotovo

            3. třetí
            4. čtvrtá

            > citace

            | A | B |
            |:--|--:|
            | 1 | 2 |

            ```swift
            let x = 1
            ```

            ---
            """
        let package = try await export(text)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("<w:pStyle w:val=\"Heading1\"/>"))
        #expect(xml.contains("<w:pStyle w:val=\"Heading2\"/>"))
        #expect(!xml.contains("Skryté"), "the frontmatter is not in the document")
        #expect(xml.contains("<w:b/><w:bCs/></w:rPr><w:t xml:space=\"preserve\">tučný</w:t>"))
        #expect(xml.contains("<w:strike/>"))
        #expect(xml.contains("<w:highlight w:val=\"yellow\"/>"))
        #expect(xml.contains("<w:rStyle w:val=\"InlineCode\"/>"))
        #expect(xml.contains("<w:rStyle w:val=\"Hyperlink\"/>"))
        #expect(package.text(of: "word/_rels/document.xml.rels")?.contains("Target=\"https://example.com/\"") == true)
        // the wikilink is its alias, as plain text, and the formula is its source
        #expect(xml.contains(">alias</w:t>"))
        #expect(xml.contains("$x^2$"))
        // a list in a list in a list, tasks with their glyphs, a numbered list from 3
        #expect(xml.contains("<w:ilvl w:val=\"2\"/>"))
        #expect(xml.contains(">\u{2610} </w:t>"))
        #expect(xml.contains(">\u{2611} </w:t>"))
        #expect(xml.contains(">úkol "))
        #expect(xml.contains(">hotovo</w:t>"))
        #expect(xml.contains("!!"))
        #expect(package.text(of: "word/numbering.xml")?.contains("<w:startOverride w:val=\"3\"/>") == true)
        #expect(xml.contains("<w:pStyle w:val=\"Quote\"/>"))
        #expect(xml.contains("<w:tblHeader/>"))
        #expect(xml.contains("<w:jc w:val=\"right\"/>"))
        #expect(xml.contains("<w:pStyle w:val=\"Code\"/>"))
        #expect(xml.contains("let x = 1"))
        #expect(xml.contains("<w:pBdr><w:bottom"))
    }

    @Test func imagesComeFromTheVaultAndKeepTheirWidth() async throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let environment = PreviewEnvironment(links: ["pic.png": PreviewLinkTarget(path: "attachments/pic.png")])
        let package = try await export(
            "![[pic.png|120]]\n\n![](attachments/pic.png)\n", vault: vault, environment: environment)
        let xml = package.text(of: "word/document.xml") ?? ""
        // 120 px wide and, as the picture is square, 120 px high
        #expect(xml.contains("<wp:extent cx=\"1143000\" cy=\"1143000\"/>"), "\(xml.suffix(2500))")
        #expect(xml.components(separatedBy: "<w:drawing>").count == 3)
        // the same file is in the document once
        #expect(package.files.filter { $0.name.hasPrefix("word/media/") }.count == 1)
    }

    @Test func aDiagramIsAPNGAtPrintResolution() async throws {
        let package = try await export("```mermaid\nflowchart LR\n  A --> B\n```\n")
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("<w:drawing>"), "\(xml.suffix(1500))")
        let media = package.files.filter { $0.name.hasPrefix("word/media/") }
        #expect(media.count == 1)
        let image = try #require(media.first.flatMap { PreviewExporter.docxImage(from: $0.data) })
        #expect(image.format == .png)
        // drawn at three times its size on the page: more than 300 px wide for a diagram that is at least 100 px
        #expect(image.pixelWidth >= 300, "\(image.pixelWidth)")
        let pageWidth = try #require(
            xml.range(of: #"cx="(\d+)""#, options: .regularExpression).flatMap {
                Int(xml[$0].dropFirst(4).dropLast())
            })
        // really three times the size on the page, on a display of any density
        let scale = Double(image.pixelWidth) / (Double(pageWidth) / 9525)
        #expect(scale > 2.9 && scale < 3.1, "\(scale)")
    }

    @Test func anEmbeddedNoteAndATasksBlockAreInTheDocument() async throws {
        let item = PreviewTaskItem(
            state: "open", text: "Zavolat", due: "2026-12-11", priority: 2, repeatText: "every week", group: "Dnes")
        let environment = PreviewEnvironment(
            links: ["Vlozena": PreviewLinkTarget(path: "Vlozena.md")],
            embeddedNotes: ["Vlozena.md": "# Vložená\n\nText vložené poznámky.\n"],
            taskViews: [PreviewTaskView.key(forBlock: "not done"): PreviewTaskView(items: [item])])
        let package = try await export("![[Vlozena]]\n\n```tasks\nnot done\n```\n", environment: environment)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("Text vložené poznámky."))
        #expect(xml.contains("<w:pStyle w:val=\"Heading1\"/>"))
        #expect(xml.contains(">\u{2610} </w:t>"))
        #expect(xml.contains(">Zavolat</w:t>"))
        #expect(xml.contains("w:color w:val=\"6E7781\""), "the due date is task metadata: \(xml.suffix(1800))")
        #expect(xml.contains("!!"))
        #expect(xml.contains(">Dnes</w:t>"))
    }

    @Test func aViewBlockIsAStaticTableAndAnUnevaluatedOneAPlaceholder() async throws {
        let body = "type: table"
        let table = PreviewViewBlock.Table(
            columns: [.init(label: "title", isNumeric: false)],
            groups: [.init(title: nil, count: 1, rows: [.init(note: 0, title: "Kolo", cells: ["Kolo"])], totals: nil)],
            totals: nil, rowCount: 1)
        let environment = PreviewEnvironment(viewBlocks: [
            PreviewTaskView.key(forBlock: body): PreviewViewBlock(content: .table(table), notes: ["P/Kolo.md"])
        ])
        let package = try await export(
            "```view\n\(body)\n```\n\n```view\ntype: kanban\n```\n", environment: environment)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("<w:tbl>"))
        #expect(xml.contains(">Kolo</w:t>"))
        #expect(xml.contains("type: kanban"))
    }

    @Test func tablesInCellsKeepTheStructureOfWord() async throws {
        let environment = PreviewEnvironment(
            links: [
                "Vlozena": PreviewLinkTarget(path: "Vlozena.md"), "Q": PreviewLinkTarget(path: "Q.md"),
                "Prazdna": PreviewLinkTarget(path: "Prazdna.md"),
            ],
            embeddedNotes: [
                "Vlozena.md": "- a\n\n  | x |\n  |---|\n  | 1 |\n",
                "Q.md": "> | x |\n> |---|\n> | 1 |\n",
                "Prazdna.md": ">\n",
            ])
        let text = """
            | A | B | C |
            |---|---|---|
            | ![[Vlozena]] | ![[Q]] | ![[Prazdna]] |

            <table></table>

            | A |
            |---|
            | 1 |
            """
        // the helper checks the rules on the whole output: a cell ends with a paragraph, a table has a row
        let package = try await export(text, environment: environment)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.components(separatedBy: "<w:tbl>").count >= 4)
    }

    @Test func aPDFAttachmentLeavesItsFileName() async throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: vault.appendingPathComponent("attachments/doc.pdf"))
        let environment = PreviewEnvironment(links: ["doc.pdf": PreviewLinkTarget(path: "attachments/doc.pdf")])
        let package = try await export("před\n\n![[doc.pdf]]\n\npo\n", vault: vault, environment: environment)
        #expect(package.text(of: "word/document.xml")?.contains(">doc.pdf</w:t>") == true)
    }

    @Test func aDiagramFarDownALongNoteIsStillThere() async throws {
        let paragraphs = (1...1500).map { "Odstavec číslo \($0) s trochou textu, aby řádek něco vážil." }
        let text = paragraphs.joined(separator: "\n\n") + "\n\n```mermaid\nflowchart LR\n  A --> B\n```\n"
        let package = try await export(text)
        let media = package.files.filter { $0.name.hasPrefix("word/media/") }
        #expect(media.count == 1, "the diagram is not silently lost")
        let image = try #require(media.first.flatMap { PreviewExporter.docxImage(from: $0.data) })
        // not cut and not stretched: the proportions of the diagram on the page (a flowchart is wide, not tall)
        #expect(image.pixelWidth > image.pixelHeight)
        #expect(image.pixelWidth >= 300)
    }

    @Test func aPictureThatIsNotThereLeavesItsDescription() async throws {
        let package = try await export("![vzdálený obrázek](https://example.com/a.svg)\n")
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("vzdálený obrázek"))
        #expect(!xml.contains("<w:drawing>"))
        #expect(package.files.allSatisfy { !$0.name.hasPrefix("word/media/") })
    }

    @Test func aHugeColspanOfARawTableStaysWithinTheColumnLimit() async throws {
        var limits = DocxLimits()
        limits.maxColumns = 5
        let package = try await export(
            "<table><tr><td colspan=\"2000000000\">a</td></tr><tr><td>b</td><td>c</td></tr></table>\n", limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.components(separatedBy: "<w:gridCol ").count - 1 <= 5)
        #expect(xml.contains(">a</w:t>") && xml.contains(">c</w:t>"))
    }

    @Test func paragraphsRightToLeftInThePreviewAreRightToLeftInWord() async throws {
        let text =
            "# כותרת ראשית\n\nפסקה קצרה בעברית.\n\n- פריט ראשון\n- פריט שני\n\n| שם | ערך |\n| --- | --- |\n| א | ב |\n\n"
            + "Odstavec česky.\n\n# Nadpis\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n"
        let xml = try await export(text).text(of: "word/document.xml") ?? ""
        // the heading, the paragraph, the two items and the four cells; the Czech blocks are as they were
        #expect(xml.components(separatedBy: "<w:bidi/>").count - 1 == 8, "\(xml.prefix(3000))")
        #expect(xml.components(separatedBy: "<w:bidiVisual/>").count - 1 == 1)
        #expect(xml.contains("<w:pPr><w:pStyle w:val=\"Heading1\"/></w:pPr><w:r><w:t xml:space=\"preserve\">Nadpis"))
    }

    @Test func theTitleOfACalloutKeepsItsDirectionInWord() async throws {
        let package = try await export("> [!note] שלום עולם!\n> Plain content in English here.\n")
        let xml = package.text(of: "word/document.xml") ?? ""
        // the title right to left, the content left to right as the callout around it
        #expect(xml.components(separatedBy: "<w:bidi/>").count - 1 == 1, "\(xml.prefix(3000))")
        #expect(xml.range(of: "<w:bidi/>").map { xml[$0.upperBound...].contains("שלום עולם!") } == true)
    }

    @Test func everyParagraphOfItsOwnKeepsItsDirectionInWord() async throws {
        // a caption right to left over a table left to right, a summary right to left
        let text =
            "| Name | Value |\n| --- | --- |\n| one | two |\n[שלום עולם!]\n\n"
            + "<details dir=\"rtl\"><summary>כותרת קצרה!</summary>\n\nPlain text.\n</details>\n"
        let xml = try await export(text).text(of: "word/document.xml") ?? ""
        #expect(xml.components(separatedBy: "<w:bidiVisual/>").count - 1 == 0, "\(xml.prefix(3000))")
        for words in ["שלום עולם!", "כותרת קצרה!"] {
            let paragraph = xml.components(separatedBy: "<w:p>").first { $0.contains(words) } ?? ""
            #expect(paragraph.contains("<w:bidi/>"), "\(words): \(paragraph)")
        }
    }

    @Test func theCaptionOfATableIsKept() async throws {
        let package = try await export("<table><caption>Popisek</caption><tr><td>a</td></tr></table>\n")
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("Popisek"))
    }

    @Test func aRowspanKeepsTheValuesUnderTheirHeaders() async throws {
        let html =
            "<table><tr><th>A</th><th>B</th></tr><tr><td rowspan=\"2\">x</td><td>y</td></tr><tr><td>z</td></tr></table>\n"
        let package = try await export(html)
        let xml = package.text(of: "word/document.xml") ?? ""
        // three rows of two cells: the row under the span starts with an empty cell, so z stays in the second column
        #expect(xml.components(separatedBy: "<w:tc>").count - 1 == 6, "\(xml.suffix(1500))")
    }

    @Test func aNoteOverTheNodeLimitIsCutShortWithANotice() async throws {
        var limits = DocxLimits()
        limits.maxNodes = 60
        let text = (1...200).map { "Odstavec \($0)" }.joined(separator: "\n\n")
        let package = try await export(text, limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("Odstavec 1<"))
        #expect(!xml.contains("Odstavec 200"))
        #expect(xml.contains("too large to export"))
    }

    @Test func nestingOverTheDepthLimitIsCutShortWithANotice() async throws {
        var limits = DocxLimits()
        limits.maxDepth = 8
        let text = String(repeating: "> ", count: 30) + "hluboko\n"
        let package = try await export(text, limits: limits)
        #expect(package.text(of: "word/document.xml")?.contains("too large to export") == true)
    }

    @Test func aDiagramOverTheSnapshotLimitLeavesItsDescription() async throws {
        var limits = DocxLimits()
        limits.maxSnapshotPixels = 1_000
        let package = try await export("```mermaid\nflowchart LR\n  A --> B\n```\n", limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("Diagram (mermaid)"))
        #expect(package.files.allSatisfy { !$0.name.hasPrefix("word/media/") })
    }

    @Test func snapshotsTogetherStayWithinTheirBudget() async throws {
        // one diagram needs far more than this, so none is taken and each leaves its description
        var limits = DocxLimits()
        limits.maxTotalSnapshotPixels = 100
        let diagram = "```mermaid\nflowchart LR\n  A --> B\n```\n"
        let package = try await export(diagram + "\n" + diagram, limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.components(separatedBy: "Diagram (mermaid)").count == 3)
    }

    @Test func theScaleOfASnapshotFallsToTheLimits() {
        let limits = DocxLimits()
        #expect(PreviewExporter.snapshotScale(of: CGSize(width: 600, height: 400), limits) == 3)
        #expect(PreviewExporter.snapshotScale(of: CGSize(width: 5_000, height: 2_000), limits) == 2)
        #expect(PreviewExporter.snapshotScale(of: CGSize(width: 4_000, height: 4_000), limits) == 1)
        #expect(PreviewExporter.snapshotScale(of: CGSize(width: 20_000, height: 10), limits) == nil)
        #expect(PreviewExporter.snapshotScale(of: CGSize(width: 10, height: 1_000_000), limits) == nil)
    }

    @Test func anImageOverThePixelLimitIsNotDecoded() {
        #expect(PreviewExporter.docxImage(from: PageHarness.png) != nil)
        #expect(PreviewExporter.docxImage(from: PageHarness.png, maxPixels: 0) == nil)
    }

    @Test func aHugeWidthOfAPictureDoesNotCrashTheExport() async throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let environment = PreviewEnvironment(links: ["pic.png": PreviewLinkTarget(path: "attachments/pic.png")])
        let huge = String(repeating: "0", count: 308)
        let package = try await export(
            "![[pic.png|1\(huge)]]\n\n![[pic.png|99999999]]\n", vault: vault, environment: environment)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.components(separatedBy: "<w:drawing>").count == 3)
    }

    @Test func aPictureOverItsLimitLeavesItsFileNameAndANotice() async throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        var limits = DocxLimits()
        limits.maxImagePixels = 0
        let environment = PreviewEnvironment(links: ["pic.png": PreviewLinkTarget(path: "attachments/pic.png")])
        let package = try await export("![[pic.png]]\n", vault: vault, environment: environment, limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(!xml.contains("<w:drawing>"))
        #expect(xml.contains(">pic.png</w:t>"))
        #expect(xml.contains("Some pictures are not in this document"))
    }

    @Test func aListOverTheNodeLimitHasNoEmptyBulletsAndAStartInRange() async throws {
        var limits = DocxLimits()
        limits.maxNodes = 40
        let items = (1...100).map { "- položka \($0)" }.joined(separator: "\n")
        let package = try await export(items + "\n\n<ol start=\"99999999999\"><li>a</li></ol>\n", limits: limits)
        let xml = package.text(of: "word/document.xml") ?? ""
        #expect(xml.contains("too large to export"))
        #expect(!xml.contains("</w:numPr><w:ind w:left=\"567\" w:hanging=\"340\"/></w:pPr></w:p>"), "an empty bullet")
        let numbering = package.text(of: "word/numbering.xml") ?? ""
        #expect(!numbering.contains("99999999999"))
    }

    @Test func lineBreaksFollowStrictLineBreaks() async throws {
        for strict in [false, true] {
            let package = try await export(
                "a\nb\n", environment: PreviewEnvironment(strictLineBreaks: strict))
            let xml = package.text(of: "word/document.xml") ?? ""
            #expect(xml.contains("<w:br/>") == !strict, "strict \(strict)")
        }
    }

    @Test func theSystemOpensWhatTheExportWrote() async throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let environment = PreviewEnvironment(links: ["pic.png": PreviewLinkTarget(path: "attachments/pic.png")])
        let exporter = exporter(vault: vault, environment: environment)
        try await exporter.load(
            text: """
                # Nadpis

                Odstavec.

                - jedna
                - dvě

                | A | B |
                |--|--|
                | 1 | 2 |

                ![[pic.png|50]]

                ```mermaid
                flowchart LR
                  A --> B
                ```

                """,
            notePath: "N.md")
        let data = try await exporter.docx(title: "Poznámka")
        let text = try NSAttributedString(
            data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil)
        #expect(text.string.contains("Nadpis"))
        #expect(text.string.contains("Odstavec."))
        #expect(text.string.contains("dvě"))
        #expect(text.string.contains("B"))
    }
}
#endif
