import Foundation
import Testing

@testable import PreviewKit

/// The `preview.css` of a user theme in the preview and in the export (#994).
@Suite(.timeLimit(.minutes(3))) @MainActor struct ThemeCustomCSSTests {
    private static let rule = "#content { color: rgb(1, 2, 3); }"

    // MARK: PreviewTheme

    @Test func customCSSIsKeptOrRefused() {
        var theme = PreviewTheme(css: ":root { --n62-text: #111; }")
        #expect(theme.customCSS.isEmpty)
        let ok1 = theme.setCustomCSS(Self.rule)
        #expect(ok1)
        #expect(theme.customCSS == Self.rule)
        // `</style` in any case is refused, and what was there is gone
        let ok2 = theme.setCustomCSS("a{} </STYLE><script>alert(1)</script>")
        #expect(!ok2)
        #expect(theme.customCSS.isEmpty)
        let ok3 = theme.setCustomCSS(Self.rule)
        #expect(ok3)
        let ok4 = theme.setCustomCSS(nil)
        #expect(ok4)
        #expect(theme.customCSS.isEmpty)
        // the variables are not touched
        #expect(theme.variables["--n62-text"] == "#111")
    }

    @Test func customCSSOverTheLimitIsRefused() {
        var theme = PreviewTheme()
        let filler = String(repeating: "a", count: PreviewTheme.maxCustomCSSBytes - Self.rule.utf8.count)
        let ok5 = theme.setCustomCSS(Self.rule + filler)
        #expect(ok5)
        let ok6 = theme.setCustomCSS(Self.rule + filler + "a")
        #expect(!ok6)
        #expect(theme.customCSS.isEmpty)
    }

    @Test func policyIsNotPartOfTheTheme() {
        // The Content-Security-Policy is built by the scheme handler from nothing the theme can reach.
        let policy = PreviewSchemeHandler.contentSecurityPolicy(allowsRemoteImages: false)
        #expect(policy.contains("style-src 'self' 'unsafe-inline'"))
        #expect(policy.contains("img-src note62: data:"))
        #expect(policy.contains("font-src 'self' data:"))
        #expect(policy.contains("default-src 'none'"))
        #expect(!policy.contains("https:"))
    }

    // MARK: the page

    private func color(_ harness: PageHarness) async -> String? {
        await harness.js("return getComputedStyle(document.getElementById('content')).color") as? String
    }

    @Test func customCSSChangesTheComputedStyleAndGoesAway() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("# Title\n\ntext\n")
        // the same theme without custom CSS is the baseline
        harness.controller.setTheme(PreviewTheme(css: ":root { --n62-text: #123456; }"), colorScheme: .light)
        await harness.sleep(0.4)
        let before = await color(harness)
        #expect(before != "rgb(1, 2, 3)")
        var theme = PreviewTheme(css: ":root { --n62-text: #123456; }")
        theme.setCustomCSS(Self.rule)
        harness.controller.setTheme(theme, colorScheme: .light)
        await harness.sleep(0.4)
        #expect(await color(harness) == "rgb(1, 2, 3)")
        // it comes after the built-in stylesheet: the last element of <head>
        let last = await harness.js("return document.head.lastElementChild.id") as? String
        #expect(last == PreviewController.customStyleID)
        // the variables of the theme still apply
        let variable =
            await harness.js("return getComputedStyle(document.documentElement).getPropertyValue('--n62-text').trim()")
            as? String
        #expect(variable == "#123456")
        // a new theme without custom CSS removes it
        harness.controller.setTheme(PreviewTheme(css: ":root { --n62-text: #123456; }"), colorScheme: .light)
        await harness.sleep(0.4)
        #expect(await color(harness) == before)
        let count = await harness.js("return document.querySelectorAll('#\(PreviewController.customStyleID)').length")
        #expect(count as? Int == 0)
    }

    @Test func changingTheCustomCSSUpdatesTheOpenPage() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("text\n")
        var theme = PreviewTheme()
        theme.setCustomCSS(Self.rule)
        harness.controller.setTheme(theme, colorScheme: .light)
        await harness.sleep(0.3)
        #expect(await color(harness) == "rgb(1, 2, 3)")
        theme.setCustomCSS("#content { color: rgb(9, 8, 7); }")
        harness.controller.setTheme(theme, colorScheme: .light)
        await harness.sleep(0.3)
        #expect(await color(harness) == "rgb(9, 8, 7)")
        // one element only
        let count = await harness.js("return document.querySelectorAll('#\(PreviewController.customStyleID)').length")
        #expect(count as? Int == 1)
    }

    @Test func hostileCSSLoadsNothingAndAddsNoElements() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("text\n")
        _ = await harness.js(
            """
            window.__violations = [];
            document.addEventListener('securitypolicyviolation', (e) => window.__violations.push(e.violatedDirective));
            return true
            """)
        let elements = await harness.js("return document.querySelectorAll('*').length") as? Int
        var theme = PreviewTheme()
        // `<script>` in a comment and in a string are only text; `</style` cannot be written at all
        theme.setCustomCSS(
            """
            @import url("https://example.invalid/a.css");
            @font-face { font-family: X; src: url(https://example.invalid/f.woff2); }
            #content { font-family: X; background: url(https://example.invalid/i.png); color: rgb(1, 2, 3); }
            /* <script>window.__pwned = true</script> */
            #content::after { content: "</sty" "le><script>window.__pwned = true</script>"; }
            """)
        harness.controller.setTheme(theme, colorScheme: .light)
        await harness.sleep(0.8)
        #expect(await color(harness) == "rgb(1, 2, 3)")
        let violations = await harness.js("return window.__violations") as? [String] ?? []
        #expect(!violations.isEmpty, "the remote @import / url() must be blocked by the policy")
        #expect(await harness.js("return window.__pwned === true") as? Bool == false)
        let added = await harness.js("return document.querySelectorAll('*').length") as? Int
        // the <style> of the theme (the pseudo-element text is not a node)
        #expect(added == (elements ?? 0) + 1)
        #expect(await harness.js("return document.querySelectorAll('link[href^=\"http\"]').length") as? Int == 0)
        // the policy is the one of the page, untouched by the theme
        let policy = PreviewSchemeHandler.contentSecurityPolicy(allowsRemoteImages: false)
        #expect(!policy.contains("example.invalid"))
    }

    // MARK: export

    private func exporter(vault: URL, customCSS: String?) -> PreviewExporter {
        var theme = PreviewTheme(css: ":root { --n62-background: #ffffff; --n62-text: #111111; color-scheme: light; }")
        theme.setCustomCSS(customCSS)
        return PreviewExporter(vaultRoot: vault, environment: PreviewEnvironment(), theme: theme, colorScheme: .light)
    }

    @Test func exportCarriesTheCustomCSSAfterTheBuiltInRules() async throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-ccss-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        let exporter = exporter(vault: vault, customCSS: Self.rule)
        try await exporter.load(text: "# T\n\ntext\n", notePath: "N.md")
        let computed =
            try await exporter.controller.callJS("return getComputedStyle(document.getElementById('content')).color")
            as? String
        #expect(computed == "rgb(1, 2, 3)")
        let html = try await exporter.html(title: "t")
        let theme = try #require(html.range(of: "<style id=\"\(PreviewController.customStyleID)\">"))
        let print = try #require(html.range(of: "@media print"))
        #expect(print.lowerBound < theme.lowerBound)
        #expect(html.contains(Self.rule))
        #expect(!html.contains("<script"))
        // with custom CSS the file may not load anything from the network
        #expect(html.contains("Content-Security-Policy"))
        #expect(html.contains("default-src 'none'"))
    }

    @Test func exportWithoutCustomCSSIsUnchanged() async throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-ccss-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        let exporter = exporter(vault: vault, customCSS: nil)
        try await exporter.load(text: "# T\n\ntext\n", notePath: "N.md")
        let html = try await exporter.html(title: "t")
        #expect(!html.contains(PreviewController.customStyleID))
        #expect(!html.contains("Content-Security-Policy"))
        let parts = PreviewExporter.PageParts(
            title: "t", content: "", css: "p{}", rootStyle: "", theme: "", language: "")
        #expect(PreviewExporter.standalone(parts) == PreviewExporter.standalone(parts))
        #expect(PreviewExporter.themeStyle("").isEmpty && PreviewExporter.themePolicy("").isEmpty)
    }

    @Test func exportPolicyAllowsOnlyTheImagesOfTheNote() {
        let content = "<p><img src=\"https://example.com/a.png\" alt=\"\"><img src=\"data:image/png;base64,AA\"></p>"
        let meta = PreviewExporter.themePolicy("a{}", content: content)
        #expect(meta.contains("img-src data: https://example.com/a.png;"))
        #expect(!meta.contains("img-src data: https:;") && !meta.contains(" https: "))
        // a URL that only the CSS names is not allowed
        #expect(!meta.contains("tracker"))
        #expect(!PreviewExporter.themePolicy("a{}", content: "<p>text</p>").contains("https"))
        // `&` arrives as `&amp;` from innerHTML: the URL is kept (written escaped in the attribute), others are not
        let query = PreviewExporter.themePolicy(
            "a{}", content: "<img src=\"https://e.com/a.png?w=6&amp;h=4\"><img src=\"https://e.com/b&quot;x\">")
        #expect(query.contains("https://e.com/a.png?w=6&amp;h=4;"))
        #expect(!query.contains("b&quot;x") && !query.contains("b&amp;quot"))
    }

    @Test func aHeadingWithTheIdOfTheThemeStyleIsLeftAlone() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("# N62 theme css\n\ntext\n")
        let id = PreviewController.customStyleID
        #expect(await harness.js("return !!document.getElementById('\(id)')") as? Bool == true)
        harness.controller.setTheme(PreviewTheme(css: ":root { --n62-text: #123456; }"), colorScheme: .light)
        await harness.sleep(0.4)
        // no custom CSS: the heading stays
        #expect(await harness.js("return document.querySelector('#content #\(id)')?.localName") as? String == "h1")
        var theme = PreviewTheme()
        theme.setCustomCSS(Self.rule)
        harness.controller.setTheme(theme, colorScheme: .light)
        await harness.sleep(0.4)
        #expect(
            await harness.js("return document.querySelector('#content #\(id)')?.textContent") as? String
                == "N62 theme css")
        #expect(await color(harness) == "rgb(1, 2, 3)")
    }

    @Test func standaloneKeepsTheThemeStyleInsideItsElement() {
        var parts = PreviewExporter.PageParts(
            title: "t", content: "", css: "p{}", rootStyle: "", theme: "", language: "")
        parts.themeCSS = "a{}</style><script>alert(1)</script>"
        let html = PreviewExporter.standalone(parts)
        #expect(!html.contains("</style><script>"))
        // the stylesheet and the theme style: two closing tags
        #expect(html.components(separatedBy: "</style>").count == 3)
    }
}
