import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Notes with Today and Home on the phone: the lists and the open note beside each other (#1729).
@MainActor
@Suite struct PhoneNotePagesTests {
    private static let onward = PhoneFinger(.onward)
    private static let back = PhoneFinger(.back)

    private func notes(showsNote: Bool = false, hasNote: Bool = true) -> PhonePagesModel {
        let pages = PhonePagesModel()
        pages.follow(.notes, showsNote: showsNote, hasNote: hasNote, animated: false)
        settle(pages)
        return pages
    }

    private func settle(_ pages: PhonePagesModel) { pages.arrived(pages.arrival) }

    private func swipe(_ pages: PhonePagesModel, _ finger: PhoneFinger) {
        pages.beginFinger(finger)
        pages.endFinger(completes: true)
        settle(pages)
    }

    // MARK: Moves

    @Test func withNothingOpenTheListStays() {
        let pages = notes(showsNote: true, hasNote: false)
        #expect(pages.front == .list)
        swipe(pages, Self.onward)
        #expect(pages.front == .list)
    }

    @Test func aFingerGoesToTheOpenNoteAndBack() {
        let pages = notes()
        swipe(pages, Self.onward)
        #expect(pages.front == .content && pages.place(after: .notes) == .notes)
        swipe(pages, Self.onward)
        #expect(pages.front == .content, "nothing is to the right of the note yet")
        swipe(pages, Self.back)
        #expect(pages.front == .list)
    }

    /// The finger over the notes of a tag goes back to the tags, which the navigation does; to the left is the note.
    @Test func overTheNotesOfATagOnlyTheWayToTheNoteIsOurs() {
        let pages = notes()
        pages.pushed[.list] = 1
        #expect(pages.target(of: Self.back) == nil)
        swipe(pages, Self.onward)
        #expect(pages.front == .content)
        swipe(pages, Self.back)
        #expect(pages.front == .list)
        var popped = false
        pages.goBack { page in popped = page == .list }
        #expect(popped)
    }

    /// Today and Home are a note, also while it is only being opened; what is on their left belongs to Notes.
    @Test(arguments: [AppPlace.today, .home])
    func theListsOfNotesAreBesideTodayAndHome(_ place: AppPlace) {
        let pages = notes(hasNote: false)
        pages.follow(place, showsNote: false, hasNote: false, animated: false)
        settle(pages)
        #expect(pages.front == .content && pages.place(after: place) == place)
        swipe(pages, Self.back)
        #expect(pages.front == .list && pages.place(after: place) == .notes)
        let strip = NotesStrip(stored: "favorites")
        #expect(strip.marked(on: pages.place(after: place), bar: [.today, .notes, .favorites]) == .favorites)
        #expect(strip.marked(on: pages.place(after: place), bar: [.today, .notes]) == .notes)
        // The place is Notes now: the finger brings back what is open, and nothing without it.
        pages.follow(.notes, showsNote: false, hasNote: true, animated: false)
        #expect(pages.front == .list && pages.target(of: Self.onward) == .content)
        pages.follow(.notes, showsNote: false, hasNote: false, animated: false)
        #expect(pages.target(of: Self.onward) == nil)
    }

    @Test func notesComesBackAsItWasLeft() {
        let pages = notes(showsNote: true)
        pages.follow(.today, showsNote: true, hasNote: true, animated: false)
        pages.follow(.notes, showsNote: true, hasNote: true, animated: false)
        #expect(pages.front == .content)
        pages.follow(.today, showsNote: false, hasNote: true, animated: false)
        pages.follow(.notes, showsNote: false, hasNote: true, animated: false)
        #expect(pages.front == .list)
        let arrival = pages.arrival
        pages.follow(.tasks, showsNote: true, hasNote: true, animated: true)
        #expect(pages.arrival == arrival, "another place has screens of its own")
    }

    @Test func onlyTodayAndHomeShareTheScreenOfNotes() {
        #expect(AppPlace.allCases.filter { $0.screen == .notes } == [.home, .today, .notes])
        #expect(AppPlace.allCases.allSatisfy { $0.screen.screen == $0.screen })
    }

    /// A view in place of the note is content like a note, and its screen is not one of a note.
    @Test func aViewIsContentToo() async throws {
        let folder = try TempFolder()
        try folder.write("Garden plan.md", "# Garden plan\n\n- [ ] Order seeds\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.abilities.showsTabs = false
        #expect(session.openNewView(definition: "type: kanban\nitems: tasks") == nil)
        #expect(session.openNotePath == nil && session.openView != nil)
        let pages = notes(hasNote: session.openNotePath != nil || session.openView != nil)
        #expect(pages.target(of: Self.onward) == .content)
    }

    // MARK: What follows the note in front

    /// Types at the end of the last line.
    private func type(_ words: String, atTheEndOf note: OpenNote, _ buffer: ViewLikeBuffer) {
        let end = note.text.utf16.count - (note.text.hasSuffix("\n") ? 1 : 0)
        buffer.applyUserEdit(
            TextEdit(
                range: NSRange(location: end, length: 0), replacement: words,
                selection: NSRange(location: end + words.utf16.count, length: 0)))
    }

    /// A swipe right after typing: the text is in the file, and the bar stops saying the words of the note.
    @Test func theNoteThatLeavesTheFrontIsSaved() async throws {
        let folder = try TempFolder()
        try folder.write("Garden plan.md", "Peas\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openLikeTheApp(session, "Garden plan.md"))
        let screens = PhoneNoteScreens()
        let front = NoteFront()
        #expect(!screens.showsNote(in: .notes))
        front.came(in: .notes, of: screens)
        front.came(in: .notes, of: screens)
        for place in [AppPlace.notes, .today, .home] { #expect(screens.showsNote(in: place)) }
        #expect(!screens.showsNote(in: .tasks))

        type(" by the fence", atTheEndOf: note, buffer)
        #expect(note.status != .saved)
        front.left(session.openNote, of: screens)
        front.left(session.openNote, of: screens)
        #expect(!screens.showsNote(in: .notes))
        // Above the text is the `id` of the note.
        let saved = await eventually {
            (try? folder.readText("Garden plan.md"))?.hasSuffix("Peas by the fence\n") == true
        }
        #expect(saved, "\((try? folder.readText("Garden plan.md")) ?? "")")
        withExtendedLifetime(buffer) {}
    }

    /// The column of a place is made again by a rotation: the new one comes before the old one is gone.
    @Test func aColumnMadeAgainStaysInFront() {
        let screens = PhoneNoteScreens()
        let (old, new) = (NoteFront(), NoteFront())
        old.came(in: .today, of: screens)
        new.came(in: .notes, of: screens)
        old.left(nil, of: screens)
        #expect(screens.showsNote(in: .notes))
        new.left(nil, of: screens)
        #expect(!screens.showsNote(in: .notes))
    }

    /// The entry stays in the editor beside the list, but its journal closes, with what was typed saved in it.
    @Test func aProtectedJournalClosesBehindTheList() async throws {
        let entry = JournalFixture.entry
        let journal = try await JournalFixture(clock: TestClock(), lockAfter: 0)
        let session = journal.session
        defer { session.stop() }
        session.abilities.showsTabs = false
        session.openJournal(containing: entry)
        let (note, buffer) = try #require(await openLikeTheApp(session, entry))
        let pages = notes(showsNote: true)
        let screens = PhoneNoteScreens()
        let front = NoteFront()
        front.came(in: .notes, of: screens)
        session.noteIsOnScreen = screens.showsNote(in: .notes)
        type(" Rain.", atTheEndOf: note, buffer)

        // A finger that gives up leaves the entry in front.
        pages.beginFinger(Self.back)
        pages.endFinger(completes: false)
        settle(pages)
        #expect(pages.front == .content && session.canRead(entry))

        swipe(pages, Self.back)
        #expect(pages.front == .list)
        front.left(session.openNote, of: screens)
        session.noteIsOnScreen = screens.showsNote(in: .notes)
        #expect(await eventually { !session.canRead(entry) && session.openNote == nil })
        #expect(session.openNotePath == entry && !session.journalNotClosed)
        // A finger to the left shows it locked, and after unlocking the text is there.
        #expect(pages.target(of: Self.onward) == .content)
        session.noteIsOnScreen = true
        session.openJournal(containing: entry)
        let isThere = await eventually { session.openNote?.text.hasSuffix(" Rain.\n") == true }
        #expect(isThere, "\(session.openNote?.text ?? "no note"), \(session.canRead(entry))")
        withExtendedLifetime(buffer) {}
    }

    /// The editor beside the list takes no keyboard, whoever gives it one; under the preview it stays covered.
    @Test func theEditorBehindTheListKeepsTheKeyboardOut() throws {
        let note = EditorConfiguration()
        #expect(note.isEditable && !note.covered.isEditable && note.covered.isHidden)
        let inPreview = NoteWorkspace.visibleConfiguration(note.covered, shown: .preview)
        #expect(inPreview.isHidden && !inPreview.isEditable)
        var readOnly = note
        readOnly.isEditable = false
        #expect(!readOnly.covered.isHidden)
    }

    // MARK: Sources of the app

    private func source(_ name: String) throws -> String {
        let app = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-iOS")
        return try String(contentsOf: app.appendingPathComponent("\(name).swift"), encoding: .utf8)
    }

    /// The phone layout turns the swipes of the rows of Notes off; the wide window of the iPad does not.
    @Test func onlyThePhoneLayoutHasNoSwipesOnRows() throws {
        for name in ["NoteRow", "FavoritesSection"] {
            let text = try source(name)
            let swipes = text.components(separatedBy: ".swipeActions(").dropFirst()
            #expect(!swipes.isEmpty)
            for swipe in swipes { #expect(swipe.prefix(80).contains("{ if hasSwipes {"), "\(name)") }
        }
        #expect(try source("NoteRow").contains("@Entry var rowsHaveSwipes = true"))
        #expect(try source("PhoneTabs").contains(#".environment(\.rowsHaveSwipes, false)"#))
        for name in ["TabletColumns", "VaultView"] { #expect(!(try source(name).contains("rowsHaveSwipes"))) }
    }

    /// A locked entry beside the list does not ask for Face ID, which would open the journal that was just left.
    @Test func aLockedNoteAsksForFaceIDOnlyInFront() throws {
        #expect(try source("LockViews").contains("path: path, asksAtOnce: isFrontPage)"))
    }
}
