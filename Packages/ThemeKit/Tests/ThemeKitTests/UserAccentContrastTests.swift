import Testing

@testable import ThemeKit

/// A pale accent the user picked once (for example with a colorful theme) stays stored when another theme is chosen.
/// Headings and links of the built-in themes are the accent, so the preview must keep them readable.
@Suite struct UserAccentContrastTests {
    private static let pale = RGBA(hex: "#F3D9F5")!
    private static let themes: [Theme] = [.note62, .paper, .highContrast]

    /// The color of `--n62-<name>` in the CSS block.
    private func variable(_ name: String, in css: String) -> RGBA? {
        let prefix = "  --n62-\(name): "
        guard let line = css.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }) else { return nil }
        return RGBA(hex: String(line.dropFirst(prefix.count).dropLast()))
    }

    @Test func paleAccentKeepsHeadingsAndLinksReadable() throws {
        for theme in Self.themes {
            for appearance in Appearance.allCases {
                let css = try #require(ThemeCSS.render(theme, appearance: appearance, accent: Self.pale))
                let background = try #require(variable("background", in: css))
                for name in ["heading", "accent"] {
                    let color = try #require(variable(name, in: css))
                    let ratio = Contrast.ratio(color, background)
                    #expect(ratio >= Contrast.aaNormalText, "\(theme.id) \(appearance) \(name): \(ratio)")
                }
            }
        }
    }

    @Test func readableAccentIsKeptAsChosen() throws {
        for preset in [RGBA(hex: "#2563EB")!, RGBA(hex: "#16A34A")!, RGBA(hex: "#EA580C")!] {
            let css = try #require(ThemeCSS.render(.note62, appearance: .light, accent: preset))
            #expect(variable("accent", in: css) == preset)
            #expect(variable("heading", in: css) == preset)
        }
        // a pale accent is fine on a dark page
        let css = try #require(ThemeCSS.render(.note62, appearance: .dark, accent: Self.pale))
        #expect(variable("heading", in: css) == Self.pale)
    }

    @Test func builtInThemesAreReadableWithoutAnAccent() throws {
        for theme in Self.themes {
            for appearance in Appearance.allCases {
                let css = try #require(ThemeCSS.render(theme, appearance: appearance))
                let heading = try #require(variable("heading", in: css))
                let background = try #require(variable("background", in: css))
                #expect(Contrast.ratio(heading, background) >= Contrast.aaNormalText)
            }
        }
    }
}
