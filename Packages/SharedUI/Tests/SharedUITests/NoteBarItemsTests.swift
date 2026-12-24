import Testing

@testable import SharedUI

@Suite struct NoteBarItemsTests {
    private let narrow: [ViewMode] = [.editor, .preview]
    private let wide: [ViewMode] = [.editor, .split, .preview]

    @Test func theNarrowBarHasOneModeButtonAndTheAgentInTheMenu() {
        let items = NoteBarItems(
            hasNote: true, offersNoteMenu: true, isNarrow: true, modes: narrow, shown: .editor)
        #expect(items.modeControl == .toggle(.preview))
        #expect(items.agentIsInMenu)
        #expect(items.showsNoteMenu)
    }

    @Test func theButtonOfThePreviewGoesToTheEditor() {
        let items = NoteBarItems(
            hasNote: true, offersNoteMenu: true, isNarrow: true, modes: narrow, shown: .preview)
        #expect(items.modeControl == .toggle(.editor))
    }

    @Test func theWideWindowKeepsThePickerAndTheAgentButton() {
        let items = NoteBarItems(
            hasNote: true, offersNoteMenu: true, isNarrow: false, modes: wide, shown: .editor)
        #expect(items.modeControl == .picker)
        #expect(!items.agentIsInMenu)
        // A wide window whose note column is too narrow for side by side is still a wide window.
        #expect(
            NoteBarItems(hasNote: true, offersNoteMenu: true, isNarrow: false, modes: narrow, shown: .editor)
                .modeControl == .picker)
    }

    @Test func aPhoneThatOffersSideBySideKeepsThePicker() {
        let items = NoteBarItems(
            hasNote: true, offersNoteMenu: true, isNarrow: true, modes: wide, shown: .editor)
        #expect(items.modeControl == .picker)
        #expect(!items.agentIsInMenu)
    }

    @Test func withoutANoteOrANoteMenuTheAgentIsAButton() {
        let empty = NoteBarItems(
            hasNote: false, offersNoteMenu: true, isNarrow: true, modes: narrow, shown: .editor)
        #expect(empty.modeControl == .none)
        #expect(!empty.showsNoteMenu)
        #expect(!empty.agentIsInMenu)
        let noMenu = NoteBarItems(
            hasNote: true, offersNoteMenu: false, isNarrow: true, modes: narrow, shown: .editor)
        #expect(!noMenu.agentIsInMenu)
    }
}
