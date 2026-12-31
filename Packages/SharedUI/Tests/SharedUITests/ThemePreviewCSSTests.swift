import Foundation
import PreviewKit
import Testing

@testable import SharedUI
@testable import ThemeKit

/// The `preview.css` of the user theme reaches the preview and the export through `ActiveTheme` (#994).
@MainActor
@Suite struct ThemePreviewCSSTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("theme-css-\(UUID().uuidString)")

    private func install(id: String, css: String?) throws {
        let folder = root.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json = """
            {"id": "\(id)", "name": "T \(id)", "version": "1.0.0", "author": "Ada", "appearances": ["light", "dark"],
             "tokens": {"light": {"accent": "#FF8800"}, "dark": {"accent": "#FF8800"}}}
            """
        try Data(json.utf8).write(to: folder.appendingPathComponent("theme.json"))
        let file = folder.appendingPathComponent("preview.css")
        if let css { try Data(css.utf8).write(to: file) } else { try? FileManager.default.removeItem(at: file) }
    }

    private func model() -> AppearanceModel {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        model.reloadUserThemes(applicationSupport: root)
        return model
    }

    @Test func activeThemeCarriesThePreviewCSSOfTheUserTheme() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try install(id: "plain", css: nil)
        try install(id: "styled", css: "#content { color: red; }")
        let model = model()
        model.selectEverywhere(theme: "styled")
        for appearance in [Appearance.light, .dark] {
            #expect(model.active(system: appearance).previewCSS == "#content { color: red; }")
            #expect(model.surface(system: appearance).previewCSS == "#content { color: red; }")
        }
        #expect(model.printing().previewCSS == "#content { color: red; }")
        model.selectEverywhere(theme: "plain")
        #expect(model.active(system: .light).previewCSS == nil)
        model.selectEverywhere(theme: Theme.note62.id)
        #expect(model.active(system: .light).previewCSS == nil)
    }

    @Test func reimportingTheThemeChangesTheActiveTheme() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try install(id: "styled", css: "a { color: red; }")
        let model = model()
        model.selectEverywhere(theme: "styled")
        let before = model.active(system: .light)
        try install(id: "styled", css: "a { color: blue; }")
        model.reloadUserThemes()
        let after = model.active(system: .light)
        // the views compare the active theme, so the open preview is updated
        #expect(before != after)
        #expect(after.previewCSS == "a { color: blue; }")
    }

    /// The rules of a dark card reach the page as rules; the variables of the page stay the ones of the page.
    @Test func previewThemeKeepsTheSurfacesApartFromTheVariables() throws {
        let json = ##"""
            {"schemaVersion": 2, "id": "test", "name": "Test", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"background": "#FFFFFF", "text": "#1F2329", "card": {"bg": "#202020"}}}}
            """##
        let theme = try ThemeParser.parse(Data(json.utf8), base: .note62, latest: Theme.builtInSchemaVersion)
        let hostile = ActiveTheme(
            theme: theme, appearance: .light, accent: nil, options: [:], previewCSS: "</style><script>")
        let preview = hostile.previewTheme(css: try #require(hostile.css))
        #expect(preview.variables["--n62-text"] == "#1F2329" && preview.rejected.isEmpty)
        #expect(preview.customCSS.hasPrefix(".view-card { color: var(--n62-text); --n62-text: #FFFFFF;"))
        #expect(!preview.customCSS.contains("script"))
        let plain = ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:])
        #expect(plain.previewTheme(css: try #require(plain.css)).customCSS.isEmpty)
    }

    @Test func previewThemeTakesTheCSSAndRefusesAHostileOne() {
        var active = ActiveTheme(
            theme: .note62, appearance: .light, accent: nil, options: [:], previewCSS: "p { margin: 0; }")
        #expect(active.previewTheme(css: ":root { --n62-text: #111; }").customCSS == "p { margin: 0; }")
        active.previewCSS = "p{}</style><script>x</script>"
        #expect(active.previewTheme(css: ":root { --n62-text: #111; }").customCSS.isEmpty)
        active.previewCSS = nil
        #expect(active.previewTheme(css: ":root { --n62-text: #111; }").customCSS.isEmpty)
    }
}
