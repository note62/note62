import Testing

@testable import SharedUI

/// The strip of icons of Notes and the bottom bar (docs/09, "iPhone").
@Suite struct NotesSectionTests {
    private let plain: [AppPlace] = [.today, .notes, .tasks]
    private let both: [AppPlace] = [.notes, .favorites, .recent, .tasks]

    @Test func theBarMarksTheSectionOrNotes() {
        for section in NotesSection.allCases {
            var strip = NotesStrip()
            strip.select(section)
            #expect(strip.marked(on: .notes, bar: plain) == .notes)
            #expect(strip.marked(on: .notes, bar: both) == section.place ?? .notes)
            // Another place marks itself, whatever Notes shows.
            #expect(strip.marked(on: .tasks, bar: both) == .tasks)
        }
    }

    @Test func everyShortcutOpensItsSection() {
        for section in NotesSection.allCases where section != .files {
            let place = AppPlace(key: section.rawValue)
            #expect(place == section.place)
            var strip = NotesStrip()
            let tap = place.map { strip.tap($0, on: .tasks, bar: both) }
            #expect(tap == .notesList)
            #expect(strip.selected == section)
        }
        var strip = NotesStrip()
        for place in [AppPlace.home, .today, .tasks, .journals, .search, .tags] {
            let tap1 = strip.tap(place, on: .notes, bar: both)
            #expect(tap1 == .otherPlace)
        }
        #expect(strip == NotesStrip())
    }

    @Test func notesOpensTheLastSectionWithoutAnItemOfItsOwn() {
        var strip = NotesStrip()
        strip.select(.recent)
        strip.select(.favorites)
        var withFavorites = strip
        let tap2 = withFavorites.tap(.notes, on: .tasks, bar: [.notes, .favorites, .tasks])
        #expect(tap2 == .notesList)
        #expect(withFavorites.selected == .recent)
        var withBoth = strip
        _ = withBoth.tap(.notes, on: .tasks, bar: both)
        #expect(withBoth.selected == .files)
        var without = strip
        let tap3 = without.tap(.notes, on: .tasks, bar: plain)
        #expect(tap3 == .notesAsLeft)
        #expect(without.selected == .favorites)
    }

    /// A note is open over the files: Favorites shows its list, not the note under another mark.
    @Test func anotherSectionShowsItsListAndTheSameOneIsAsLeft() {
        var strip = NotesStrip()
        let tap4 = strip.tap(.favorites, on: .notes, bar: both)
        #expect(tap4 == .notesList)
        let tap5 = strip.tap(.tasks, on: .notes, bar: both)
        #expect(tap5 == .otherPlace)
        let tap6 = strip.tap(.favorites, on: .tasks, bar: both)
        #expect(tap6 == .notesAsLeft)
        // The second tap on the marked item goes from a note to the list.
        let tap7 = strip.tap(.favorites, on: .notes, bar: both)
        #expect(tap7 == .notesList)
        #expect(strip.selected == .favorites)
        let tap8 = strip.tap(.notes, on: .notes, bar: both)
        #expect(tap8 == .notesList)
        #expect(strip.selected == .files)
        let tap9 = strip.tap(.notes, on: .notes, bar: both)
        #expect(tap9 == .notesList)
        #expect(strip.selected == .files)
    }

    @Test func theChoiceIsStored() {
        var strip = NotesStrip()
        #expect(strip.selected == .files)
        strip.select(.recent)
        strip.select(.favorites)
        #expect(NotesStrip(stored: strip.stored) == strip)
        #expect(strip.stored == "favorites,recent,files")
    }

    @Test(arguments: [
        ("", NotesSection.files), ("nonsense", .files), ("graph,recent", .recent), ("recent,recent,files", .recent),
        (",,", .files),
    ])
    func anUnknownStoredValueIsLeftOut(stored: String, selected: NotesSection) {
        #expect(NotesStrip(stored: stored).selected == selected)
    }

    /// The menu leaves out what is in the strip, and no place gets lost.
    @Test(arguments: ["", "notes", "home,notes,favorites", "recent,notes,tags", "notes,tasks,journals,search,tags"])
    func everyPlaceIsInTheBarTheMenuOrTheStrip(stored: String) {
        let choice = PhoneBarChoice(stored: stored)
        let bar = choice.bar(hasHomePage: true, dailyNotes: true)
        let menu = choice.menu(hasHomePage: true, dailyNotes: true)
        #expect(!menu.contains(.favorites) && !menu.contains(.recent))
        for place in AppPlace.allCases {
            #expect(bar.contains(place) || menu.contains(place) || NotesSection(place: place) != nil)
        }
    }
}
