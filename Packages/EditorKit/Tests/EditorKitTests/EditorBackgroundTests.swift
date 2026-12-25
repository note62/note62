#if canImport(AppKit)
import Testing
import ThemeKit

@testable import EditorKit

/// An editor inside a box of another color than the page (the window of the menu bar icon, #1303).
@MainActor
@Suite("The background of an editor")
struct EditorBackgroundTests {
    @Test("The color of the configuration replaces the one of the theme under the text")
    func theGivenColorReplacesTheBackgroundOfTheTheme() throws {
        let box = try #require(RGBA(hex: "#D6E4F7"))
        let plain = EditorStyle(theme: .note62, appearance: .light)
        let boxed = EditorStyle(theme: .note62, appearance: .light, background: box)
        #expect(plain.backgroundColor == plain.tokens[.background].platformColor)
        #expect(boxed.backgroundColor == box.platformColor)
        // Only the surface: the other colors stay the ones of the theme.
        #expect(boxed.tokens == plain.tokens)
    }
}
#endif
