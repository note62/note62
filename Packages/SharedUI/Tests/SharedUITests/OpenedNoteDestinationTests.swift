import Testing

@testable import SharedUI

@Suite struct OpenedNoteDestinationTests {
    @Test func aPhoneOnAnotherTabSwitchesToNotesAndShowsTheNote() {
        let target = OpenedNoteDestination.destination(isPhone: true, notesTabSelected: false)
        #expect(target == OpenedNoteDestination(selectsNotesTab: true, showsNote: true))
    }

    @Test func aPhoneOnTheNotesTabOnlyShowsTheNote() {
        let target = OpenedNoteDestination.destination(isPhone: true, notesTabSelected: true)
        #expect(target == OpenedNoteDestination(selectsNotesTab: false, showsNote: true))
    }

    @Test func aTabletHasNoTabsToSwitch() {
        for selected in [true, false] {
            let target = OpenedNoteDestination.destination(isPhone: false, notesTabSelected: selected)
            #expect(target == OpenedNoteDestination(selectsNotesTab: false, showsNote: true))
        }
    }
}
