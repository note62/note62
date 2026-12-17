import Foundation
import Testing

@testable import PreviewKit

#if os(macOS)
import PDFKit
#endif

@Suite(.timeLimit(.minutes(3))) struct ExportDocumentTests {
    @Test func standaloneEscapesTitleAndRootAttributes() {
        let html = PreviewExporter.standalone(
            .init(
                title: "A <b> & \"c\"", content: "<p>x</p>", css: "p{}", rootStyle: "--n62-text: #111;",
                theme: "dark", language: "cs"))
        #expect(html.contains("<title>A &lt;b&gt; &amp; &quot;c&quot;</title>"))
        #expect(html.contains("<html lang=\"cs\" data-theme=\"dark\" style=\"--n62-text: #111;\">"))
        #expect(html.contains("<main id=\"content\">\n<p>x</p>\n</main>"))
        #expect(!html.contains("<script"))
    }

    @Test func standaloneKeepsTheStylesheetInsideItsElement() {
        let css = "a{}</style><script>alert(1)</script>"
        let html = PreviewExporter.standalone(
            .init(title: "t", content: "", css: css, rootStyle: "", theme: "", language: ""))
        #expect(!html.contains("</style><script>"))
        #expect(html.components(separatedBy: "</style>").count == 2)
    }

    @Test func imagesOfTheVaultBecomeDataURIs() throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: vault.appendingPathComponent("attachments/a b.png"))
        try Data("secret".utf8).write(to: vault.appendingPathComponent(".hidden.png"))
        let html = """
            <img src="note62://vault/attachments/a%20b.png"> <img src="note62://vault/missing.png">\
            <img src="note62://vault/.hidden.png"> <img src="https://example.com/x.png">
            """
        let result = PreviewExporter.inlineImages(in: html, vaultRoot: vault)
        #expect(result.contains("<img src=\"data:image/png;base64,AQID\">"))
        #expect(result.contains("src=\"note62://vault/missing.png\""))
        #expect(result.contains("src=\"note62://vault/.hidden.png\""))
        #expect(result.contains("src=\"https://example.com/x.png\""))
        #expect(!result.contains("c2VjcmV0"))
    }

    @Test func imagesBeyondTheLimitAreLeftAlone() throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        try Data(count: 100).write(to: vault.appendingPathComponent("big.png"))
        let result = PreviewExporter.inlineImages(
            in: "<img src=\"note62://vault/big.png\">", vaultRoot: vault, limit: 50)
        #expect(result == "<img src=\"note62://vault/big.png\">")
    }

    @Test func linksIntoTheVaultLoseTheirAddress() {
        let html = "<a class=\"wikilink\" href=\"note62://vault/A%20b.md\">A</a> <a href=\"https://example.com\">x</a>"
        #expect(
            PreviewExporter.withoutVaultLinks(html)
                == "<a class=\"wikilink\">A</a> <a href=\"https://example.com\">x</a>")
    }

    @Test func theButtonThatOpensAViewBlockIsNotExported() {
        let html =
            "<div class=\"view-head\"><button type=\"button\" class=\"view-open\">Open as a view</button></div>"
            + "<button type=\"button\">x</button>"
        #expect(
            PreviewExporter.withoutViewButtons(html)
                == "<div class=\"view-head\"></div><button type=\"button\">x</button>")
    }

    @Test func noVaultNoChange() {
        let html = "<img src=\"note62://vault/a.png\">"
        #expect(PreviewExporter.inlineImages(in: html, vaultRoot: nil) == html)
    }
}

#if os(macOS)
@Suite(.serialized, .timeLimit(.minutes(3))) @MainActor struct ExportPageTests {
    private func exporter(vault: URL?) -> PreviewExporter {
        let theme = PreviewTheme(css: ":root { --n62-background: #112233; --n62-text: #eeeeee; color-scheme: dark; }")
        return PreviewExporter(vaultRoot: vault, environment: PreviewEnvironment(), theme: theme, colorScheme: .dark)
    }

    @Test func htmlHasTheRenderedNoteTheThemeAndNoScript() async throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        try PageHarness.png.write(to: vault.appendingPathComponent("attachments/pic.png"))
        let exporter = exporter(vault: vault)
        try await exporter.load(
            text: "# Nadpis\n\nText s **tučným**.\n\n![[pic.png]]\n\n![](attachments/pic.png)\n", notePath: "N.md")
        let html = try await exporter.html(title: "Moje poznámka")
        #expect(html.contains("<title>Moje poznámka</title>"))
        #expect(html.contains("Nadpis"))
        #expect(html.contains("<strong>tučným</strong>"))
        #expect(html.contains("--n62-background"))
        #expect(html.contains("data-theme=\"dark\""))
        #expect(html.contains("data:image/png;base64,"))
        #expect(!html.contains("note62://vault"))
        #expect(!html.contains("<script"))
        #expect(!html.contains("@font-face"))
    }

    @Test func htmlHasAProtectedImageOnlyWhileTheHostDecryptsIt() async throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        try Data("ciphertext".utf8).write(to: vault.appendingPathComponent("attachments/pic.png.n62lock"))
        let text = "![](attachments/pic.png)\n"
        let png = PageHarness.png
        let encoded = png.base64EncodedString()

        let unlocked = exporter(vault: vault)
        unlocked.controller.protectedResourceLoader = { _ in .data(png) }
        try await unlocked.load(text: text, notePath: "N.md")
        let shown = try await unlocked.html(title: "t")
        #expect(shown.contains("data:image/png;base64," + encoded))

        // A locked session gives no content: nothing is inlined.
        let locked = exporter(vault: vault)
        locked.controller.protectedResourceLoader = { _ in .locked }
        try await locked.load(text: text, notePath: "N.md")
        let hidden = try await locked.html(title: "t")
        #expect(!hidden.contains(encoded))
        #expect(!hidden.contains("data:image/png"))
    }

    @Test func theCollectionOfProtectedImagesStaysWithinTheBudgetOfTheExport() async throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        for name in ["a.png", "b.png", "scan"] {
            try Data("cipher".utf8).write(to: vault.appendingPathComponent("attachments/\(name).n62lock"))
        }
        let png = PageHarness.png
        let budget = png.count + png.count / 2  // room for one image only
        let exporter = exporter(vault: vault)
        exporter.imageBudget = budget
        exporter.controller.protectedResourceLoader = { _ in .data(png) }
        try await exporter.load(text: "![](attachments/a.png)\n\n![](attachments/b.png)\n", notePath: "N.md")
        let html = try await exporter.html(title: "t")
        let inlined = html.components(separatedBy: "data:image/png;base64,").count - 1
        #expect(inlined == 1)
        // What is collected stays within the budget (nothing is held that cannot be exported).
        let page = "<img src=\"note62://vault/attachments/a.png\"><img src=\"note62://vault/attachments/b.png\">"
        let collected = await exporter.protectedImages(in: page, budget: budget)
        #expect(collected.count == 1)
        #expect(collected.values.reduce(0) { $0 + $1.bytes.count } <= budget)

        // An attachment without an extension is found and exported as well.
        let plain = self.exporter(vault: vault)
        plain.controller.protectedResourceLoader = { _ in .data(png) }
        try await plain.load(text: "![](attachments/scan)\n", notePath: "N.md")
        let shown = try await plain.html(title: "t")
        #expect(shown.contains("data:image/png;base64,"))
    }

    @Test func exportCarriesNoPositionsInTheSource() async throws {
        let exporter = PreviewExporter(
            vaultRoot: nil, environment: PreviewEnvironment(),
            theme: PreviewTheme(css: ":root { color-scheme: light; }"),
            colorScheme: .light)
        try await exporter.load(text: "Text **tučný** a \\* #tag &amp; konec\n", notePath: "N.md")
        let html = try await exporter.html(title: "T")
        #expect(!html.contains("data-sp"))
        #expect(!html.contains("data-sl"))
        #expect(html.contains("<strong>tučný</strong>"))
        #expect(html.contains("class=\"tag\""))
        #expect(html.contains("a * "))
    }

    @Test func exportDrawsASingleLineBreakUnlessStrict() async throws {
        let theme = PreviewTheme(css: ":root { color-scheme: light; }")
        for strict in [false, true] {
            let exporter = PreviewExporter(
                vaultRoot: nil, environment: PreviewEnvironment(strictLineBreaks: strict), theme: theme,
                colorScheme: .light)
            try await exporter.load(text: "a\nb\n", notePath: "N.md")
            let html = try await exporter.html(title: "T")
            #expect(html.contains("a<br>") == !strict, "strict \(strict)")
        }
    }

    /// A diagram file that the note embeds is exported like a block of code with a diagram: as the SVG it was drawn as.
    @Test func htmlHasAnEmbeddedDiagramFileAsSVG() async throws {
        let theme = PreviewTheme(css: ":root { --n62-background: #ffffff; --n62-text: #111111; }")
        let path = "tok.mmd.n62diagram.md"
        let shown = PreviewExporter(
            vaultRoot: nil,
            environment: PreviewEnvironment(
                links: ["tok.mmd": PreviewLinkTarget(path: path)],
                embeddedNotes: [path: "```mermaid\nflowchart LR\n  A --> B\n```\n"]),
            theme: theme, colorScheme: .light)
        try await shown.load(text: "![[tok.mmd]]\n", notePath: "N.md")
        let html = try await shown.html(title: "t")
        #expect(html.contains("<svg"), "\(html.prefix(1500))")
        #expect(!html.contains("<script"))
        #expect(!html.contains("class=\"wikilink unresolved"))
    }

    @Test func htmlHasAViewBlockAsStaticTextOrAPlaceholder() async throws {
        let body = "type: table"
        let table = PreviewViewBlock.Table(
            columns: [.init(label: "title", isNumeric: false)],
            groups: [.init(title: nil, count: 1, rows: [.init(note: 0, title: "Kolo", cells: ["Kolo"])], totals: nil)],
            totals: nil, rowCount: 1)
        let theme = PreviewTheme(css: ":root { --n62-background: #ffffff; --n62-text: #111111; }")
        let text = "```view\n\(body)\n```\n\n```view\ntype: kanban\n```\n"
        let shown = PreviewExporter(
            vaultRoot: nil,
            environment: PreviewEnvironment(
                viewBlocks: [
                    PreviewTaskView.key(forBlock: body): PreviewViewBlock(content: .table(table), notes: ["P/Kolo.md"])
                ]), theme: theme, colorScheme: .light)
        try await shown.load(text: text, notePath: "N.md")
        let html = try await shown.html(title: "t")
        #expect(html.contains("<td><a class=\"view-note\" data-view-note=\"0\">Kolo</a></td>"), "\(html.prefix(2000))")
        #expect(!html.contains("<button type=\"button\" class=\"view-open\""))
        #expect(!html.contains("note62://vault"))
        // the block that the host did not evaluate is a placeholder with the first line of its definition
        #expect(html.contains("view-placeholder"))
    }

    @Test func pdfHasTheTextAndMoreThanOnePageForALongNote() async throws {
        let exporter = exporter(vault: nil)
        let paragraphs = (1...160).map { "Odstavec číslo \($0) s trochou textu, aby řádek něco vážil." }
        try await exporter.load(text: "# Dlouhá poznámka\n\n" + paragraphs.joined(separator: "\n\n"), notePath: "N.md")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(
            "note62-export-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        try await exporter.writePDF(to: file, title: "Dlouhá poznámka")
        let document = try #require(PDFDocument(url: file))
        #expect(document.pageCount > 1)
        let text = document.string ?? ""
        #expect(text.contains("Dlouhá poznámka"))
        #expect(text.contains("Odstavec číslo 160"))
    }
}
#endif
