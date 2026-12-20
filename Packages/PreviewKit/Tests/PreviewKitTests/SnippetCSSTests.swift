import Foundation
import Testing

@testable import PreviewKit

/// The CSS snippets of a vault in the preview and in the export (#995): they use the injection point of the
/// `preview.css` of the theme (#994), after it, and keep the same safety.
@Suite(.timeLimit(.minutes(3))) @MainActor struct SnippetCSSTests {
    private static let themeRule = "#content { color: rgb(1, 2, 3); }"
    private static let snippetRule = "#content { color: rgb(9, 8, 7); }"

    // MARK: PreviewTheme

    @Test func snippetsGoAfterTheCSSOfTheTheme() {
        var theme = PreviewTheme()
        theme.setCustomCSS(Self.themeRule)
        theme.setSnippetCSS(Self.snippetRule)
        #expect(theme.customCSS == Self.themeRule + "\n" + Self.snippetRule)
        // each one alone
        theme.setCustomCSS(nil)
        #expect(theme.customCSS == Self.snippetRule)
        theme.setCustomCSS(Self.themeRule)
        theme.setSnippetCSS(nil)
        #expect(theme.customCSS == Self.themeRule)
    }

    @Test func refusedSnippetsLeaveTheThemeAlone() {
        var theme = PreviewTheme()
        theme.setCustomCSS(Self.themeRule)
        let closing = theme.setSnippetCSS("a{} </STYLE><script>alert(1)</script>")
        #expect(!closing)
        #expect(theme.customCSS == Self.themeRule)
        let filler = String(repeating: "a", count: PreviewTheme.maxSnippetCSSBytes)
        let fits = theme.setSnippetCSS(filler)
        let tooLarge = theme.setSnippetCSS(filler + "a")
        #expect(fits)
        #expect(!tooLarge)
        #expect(theme.customCSS == Self.themeRule)
        // a refused theme CSS leaves the snippets alone
        theme.setSnippetCSS(Self.snippetRule)
        let refused = theme.setCustomCSS("</style>")
        #expect(!refused)
        #expect(theme.customCSS == Self.snippetRule)
    }

    // MARK: the page

    private func color(_ harness: PageHarness) async -> String? {
        await harness.js("return getComputedStyle(document.getElementById('content')).color") as? String
    }

    @Test func aSnippetOverridesTheThemeInOneElementAndGoesAway() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("text\n")
        var theme = PreviewTheme()
        theme.setCustomCSS(Self.themeRule)
        harness.controller.setTheme(theme, colorScheme: .light)
        await harness.sleep(0.3)
        #expect(await color(harness) == "rgb(1, 2, 3)")
        theme.setSnippetCSS(Self.snippetRule)
        harness.controller.setTheme(theme, colorScheme: .light)
        await harness.sleep(0.3)
        #expect(await color(harness) == "rgb(9, 8, 7)")
        // the same single element as for the theme: no second injection point
        let count = await harness.js(
            "return document.querySelectorAll('style#\(PreviewController.customStyleID)').length")
        #expect(count as? Int == 1)
        theme.setSnippetCSS(nil)
        harness.controller.setTheme(theme, colorScheme: .light)
        await harness.sleep(0.3)
        #expect(await color(harness) == "rgb(1, 2, 3)")
    }

    @Test func hostileSnippetLoadsNothingAndKeepsThePolicy() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("text\n")
        _ = await harness.js(
            """
            window.__violations = [];
            document.addEventListener('securitypolicyviolation', (e) => window.__violations.push(e.violatedDirective));
            return true
            """)
        var theme = PreviewTheme()
        theme.setSnippetCSS(
            """
            @import url("https://example.invalid/a.css");
            #content { background: url(https://example.invalid/i.png); color: rgb(1, 2, 3); }
            #content::after { content: "</sty" "le><script>window.__pwned = true</script>"; }
            """)
        harness.controller.setTheme(theme, colorScheme: .light)
        await harness.sleep(0.8)
        #expect(await color(harness) == "rgb(1, 2, 3)")
        let violations = await harness.js("return window.__violations") as? [String] ?? []
        #expect(!violations.isEmpty, "the remote @import / url() must be blocked by the policy")
        #expect(await harness.js("return window.__pwned === true") as? Bool == false)
        let policy = PreviewSchemeHandler.contentSecurityPolicy(allowsRemoteImages: false)
        #expect(policy.contains("style-src 'self' 'unsafe-inline'"))
        #expect(policy.contains("img-src note62: data:"))
        #expect(policy.contains("font-src 'self' data:"))
        #expect(policy.contains("default-src 'none'"))
        #expect(!policy.contains("example.invalid") && !policy.contains("https:"))
    }

    // MARK: export

    private func exporter(vault: URL, themeCSS: String?, snippets: String?) -> PreviewExporter {
        var theme = PreviewTheme(css: ":root { --n62-background: #ffffff; --n62-text: #111111; color-scheme: light; }")
        theme.setCustomCSS(themeCSS)
        theme.setSnippetCSS(snippets)
        return PreviewExporter(vaultRoot: vault, environment: PreviewEnvironment(), theme: theme, colorScheme: .light)
    }

    @Test func exportCarriesSnippetsAfterTheThemeWithThePolicy() async throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-snip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        for themeCSS in [Self.themeRule, nil] {
            let exporter = exporter(vault: vault, themeCSS: themeCSS, snippets: Self.snippetRule)
            try await exporter.load(text: "# T\n\ntext\n", notePath: "N.md")
            let computed =
                try await exporter.controller.callJS(
                    "return getComputedStyle(document.getElementById('content')).color")
                as? String
            #expect(computed == "rgb(9, 8, 7)")
            let html = try await exporter.html(title: "t")
            let style = try #require(html.range(of: "<style id=\"\(PreviewController.customStyleID)\">"))
            let print = try #require(html.range(of: "@media print"))
            #expect(print.lowerBound < style.lowerBound)
            let snippet = try #require(html.range(of: Self.snippetRule))
            #expect(style.upperBound <= snippet.lowerBound)
            if themeCSS != nil, let theme = html.range(of: Self.themeRule) {
                #expect(theme.upperBound <= snippet.lowerBound)
            }
            // snippets alone are enough for the policy of the file: it loads nothing from the network
            #expect(html.contains("Content-Security-Policy"))
            #expect(html.contains("default-src 'none'"))
            #expect(!html.contains("<script"))
        }
    }

    @Test func exportWithoutSnippetsOrThemeCSSIsUnchanged() async throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-snip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vault) }
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        let exporter = exporter(vault: vault, themeCSS: nil, snippets: nil)
        try await exporter.load(text: "# T\n\ntext\n", notePath: "N.md")
        let html = try await exporter.html(title: "t")
        #expect(!html.contains(PreviewController.customStyleID))
        #expect(!html.contains("Content-Security-Policy"))
    }
}
