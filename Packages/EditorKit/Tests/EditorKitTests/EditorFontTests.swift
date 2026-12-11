#if canImport(AppKit)
import AppKit
import Testing

@testable import EditorKit

/// The font of the editor comes from `fonts.editor` of the theme (docs/14); the app bundles no font.
@MainActor
@Suite struct EditorFontTests {
    @Test func theSystemMonospacedFontIsTheDefault() {
        let font = EditorStyle.makeFont(name: "system-mono", size: 13.5, bold: false, italic: false)
        #expect(font.isFixedPitch)
        #expect(font.pointSize == 13.5)
    }

    @Test func aFontThatIsNotInstalledFallsBackToTheMonospacedSystemFont() {
        let font = EditorStyle.makeFont(name: "No Such Font Family 9271", size: 14, bold: true, italic: false)
        #expect(font.isFixedPitch)
        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
    }

    @Test func anInstalledFamilyIsUsed() throws {
        let family = try #require(NSFontManager.shared.availableFontFamilies.first { $0 == "Menlo" })
        let font = EditorStyle.makeFont(name: family, size: 14, bold: false, italic: false)
        #expect(font.familyName == "Menlo")
    }

    @Test func theSerifKeywordGivesASerifSystemFont() {
        let font = EditorStyle.makeFont(name: "system-serif", size: 14, bold: false, italic: false)
        #expect(!font.isFixedPitch)
    }
}
#endif
