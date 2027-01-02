import Testing

@testable import SharedUI

/// The strip of icons of Notes and the bottom bar (docs/09, "iPhone").
@Suite struct NotesSectionTests {
    private let plain: [AppPlace] = [.today, .notes, .tasks]
    private let both: [AppPlace] = [.notes, .favorites, .recent, .tasks]
    /// Every shortcut, more than a bar holds.
    private let all: [AppPlace] = [.notes, .favorites, .recent, .tags, .views, .search, .tasks]

    @Test func theIconsHaveTheirOrder() {
        #expect(NotesSection.allCases == [.files, .favorites, .recent, .tags, .views, .search])
    }

    @Test func theBarMarksTheSectionOrNotes() {
        for section in NotesSection.allCases {
            var strip = NotesStrip()
            strip.select(section)
            #expect(strip.marked(on: .notes, bar: plain) == .notes)
            #expect(strip.marked(on: .notes, bar: all) == section.place ?? .notes)
            // Without Notes in the bar there is only the item of the section, or none: then More is marked.
            #expect(strip.marked(on: .notes, bar: [.today, .favorites]) == (section == .favorites ? .favorites : nil))
            #expect(strip.marked(on: .journals, bar: both) == nil)
            // Another place marks itself, whatever Notes shows.
            #expect(strip.marked(on: .tasks, bar: both) == .tasks)
        }
    }

    @Test func everyShortcutOpensItsSection() {
        for section in NotesSection.allCases where section != .files {
            let place = AppPlace(key: section.rawValue)
            #expect(place == section.place)
            var strip = NotesStrip()
            let tap = place.map { strip.tap($0, on: .tasks, bar: all) }
            #expect(tap == .notesList)
            #expect(strip.selected == section)
        }
        var strip = NotesStrip()
        for place in [AppPlace.home, .today, .tasks, .journals] {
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

    @Test func theNotesOfATagAreInThePlaceOfTheTags() {
        var strip = NotesStrip()
        strip.showNotes(of: "garden")
        #expect(strip.selected == .tags && strip.tag == "garden")
        // Another place and back: as it was left.
        let away = strip.tap(.tasks, on: .notes, bar: both)
        let back = strip.tap(.notes, on: .tasks, bar: both)
        #expect(away == .otherPlace && back == .notesAsLeft)
        #expect(strip.tag == "garden")
        // The second tap, and a tap on the icon, go to all the tags.
        var second = strip
        let again = second.tap(.tags, on: .notes, bar: all)
        #expect(again == .notesList)
        #expect(second.selected == .tags && second.tag == nil)
        for section in NotesSection.allCases {
            var other = strip
            other.select(section)
            #expect(other.selected == section && other.tag == nil)
        }
        #expect(NotesStrip(stored: strip.stored).tag == nil)
    }

    @Test("A wide window shows the list beside the note unless its column is hidden")
    func listOnScreen() {
        func shows(wide: Bool, hidden: Bool = false, top: Bool = false, note: Bool = true) -> Bool {
            NotesStrip.showsList(isWide: wide, isListHidden: hidden, isNoteOnTop: top, hasNote: note)
        }
        #expect(shows(wide: true, top: true))
        #expect(!shows(wide: true, hidden: true))
        #expect(shows(wide: true, hidden: true, note: false))
        #expect(shows(wide: false, hidden: true))
        #expect(!shows(wide: false, top: true))
    }

    /// Search and Tags come back after a restart, a note over them comes back itself.
    @Test func aWindowComesBackToSearchAndTags() {
        for section in NotesSection.allCases {
            var strip = NotesStrip()
            strip.select(section)
            let stored = strip.stored(on: .notes, showsList: true)
            #expect(stored == ([.search, .tags].contains(section) ? section.rawValue : ""))
            #expect(strip.stored(on: .notes, showsList: false) == "")
            #expect(strip.stored(on: .tasks, showsList: true) == "")
            guard let place = AppPlace(stored: stored) else { continue }
            var restored = NotesStrip()
            let shown = restored.restore(place)
            #expect(shown == .notes && restored.selected == section)
        }
        var strip = NotesStrip()
        let journals = strip.restore(.journals)
        #expect(journals == .journals && strip == NotesStrip())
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

    /// More leaves out what is in the strip, and no place gets lost.
    @Test(arguments: ["", "notes", "home,notes,favorites", "recent,notes,tags", "notes,tasks,journals,search,tags"])
    func everyPlaceIsInTheBarInMoreOrInTheStrip(stored: String) {
        let choice = PhoneBarChoice(stored: stored)
        let bar = choice.bar(hasHomePage: true, dailyNotes: true)
        let more = choice.more(hasHomePage: true, dailyNotes: true)
        #expect(more.allSatisfy { NotesSection(place: $0) == nil })
        for place in AppPlace.allCases {
            #expect(bar.contains(place) || more.contains(place) || NotesSection(place: place) != nil)
        }
    }
}
