import EditorKit
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

@Suite struct NoteWorkspaceTests {
    @Test func sideBySideNeedsRoom() {
        #expect(NoteWorkspace.layout(.split, width: 580, minimumSplitWidth: 640) == .editor)
        #expect(NoteWorkspace.layout(.split, width: 640, minimumSplitWidth: 640) == .split)
        // The Mac has no limit.
        #expect(NoteWorkspace.layout(.split, width: 100, minimumSplitWidth: 0) == .split)
    }

    @Test func otherModesDoNotDependOnWidth() {
        #expect(NoteWorkspace.layout(.editor, width: 100, minimumSplitWidth: 640) == .editor)
        #expect(NoteWorkspace.layout(.preview, width: 100, minimumSplitWidth: 640) == .preview)
    }

    @MainActor @Test func aCoveredNoteOffersNoSearchToTheCommands() {
        let find = EditorFind()
        #expect(NoteWorkspace.searchable(find, covered: false) === find)
        #expect(NoteWorkspace.searchable(find, covered: true) == nil)
    }

    @MainActor @Test func theHiddenEditorOfThePreviewModeTakesNoEdits() {
        let editable = EditorConfiguration(isEditable: true)
        #expect(!NoteWorkspace.visibleConfiguration(editable, shown: .preview).isEditable)
        #expect(NoteWorkspace.visibleConfiguration(editable, shown: .editor).isEditable)
        #expect(NoteWorkspace.visibleConfiguration(editable, shown: .split).isEditable)
        #expect(NoteWorkspace.visibleConfiguration(editable, shown: .preview).isHidden)
        #expect(!NoteWorkspace.visibleConfiguration(editable, shown: .split).isHidden)
        let readOnly = EditorConfiguration(isEditable: false)
        #expect(!NoteWorkspace.visibleConfiguration(readOnly, shown: .preview).isHidden)
        #expect(!NoteWorkspace.visibleConfiguration(readOnly, shown: .editor).isEditable)
    }
}

@Suite struct ThemePaletteTests {
    @Test func followsTheAppearance() {
        let light = ThemePalette(ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:]))
        let dark = ThemePalette(ActiveTheme(theme: .note62, appearance: .dark, accent: nil, options: [:]))
        #expect(light != dark)
        #expect(light.background != dark.background)
        #expect(light.danger != dark.danger)
    }

    @Test func fallbackIsTheLightDefaultTheme() {
        let light = ThemePalette(ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:]))
        #expect(ThemePalette.fallback == light)
    }
}
