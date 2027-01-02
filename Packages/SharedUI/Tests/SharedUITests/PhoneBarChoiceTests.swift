import Testing

@testable import SharedUI

@Suite struct PhoneBarChoiceTests {
    private let standard: [AppPlace] = [.home, .today, .notes, .tasks, .journals]

    @Test func theBarOfTheStart() {
        let choice = PhoneBarChoice()
        #expect(choice.bar == standard)
        #expect(choice.others == [.favorites, .recent, .tags, .views, .search])
        #expect(choice.bar(hasHomePage: false, dailyNotes: true) == [.today, .notes, .tasks, .journals])
        #expect(choice.bar(hasHomePage: true, dailyNotes: false) == [.home, .notes, .tasks, .journals])
        #expect(choice.bar(hasHomePage: false, dailyNotes: false) == [.notes, .tasks, .journals])
        for (home, daily) in [(true, true), (true, false), (false, true), (false, false)] {
            #expect(choice.more(hasHomePage: home, dailyNotes: daily).isEmpty)
        }
        #expect(choice.rows.count == AppPlace.allCases.count + 2)
    }

    /// Favorites was in the bar of the start of an older version: a bar that was changed keeps it, and Journals, which
    /// was in the menu then, is in More.
    @Test func aBarChosenInAnOlderVersionStays() {
        let choice = PhoneBarChoice(stored: "home,today,notes,tasks,favorites")
        #expect(choice.bar == [.home, .today, .notes, .tasks, .favorites])
        #expect(choice.stored == "home,today,notes,tasks,favorites")
        #expect(choice.more(hasHomePage: true, dailyNotes: true) == [.journals])
    }

    @Test func aChoiceComesBackAsStored() {
        var choice = PhoneBarChoice()
        choice.setInBar(.home, false)
        choice.setInBar(.search, true)
        #expect(PhoneBarChoice(stored: choice.stored) == choice)
        #expect(choice.bar == [.today, .notes, .tasks, .journals, .search])
    }

    @Test(arguments: [
        ("nonsense", [AppPlace.home, .today, .notes, .tasks, .journals]),
        ("tags,graph,notes,tags", [.tags, .notes]),
        ("none,graph", [.home, .today, .notes, .tasks, .journals]),
        ("none,tasks", [.tasks]),
        ("tasks,search", [.tasks, .search]),
        ("home,today,tasks,favorites,search,recent,notes", [.home, .today, .tasks, .favorites, .search]),
        ("notes,home,today,tasks,favorites,search", [.notes, .home, .today, .tasks, .favorites]),
    ])
    func aStoredChoiceOfAnotherVersionFallsBack(stored: String, bar: [AppPlace]) {
        #expect(PhoneBarChoice(stored: stored).bar == bar)
    }

    @Test func notesCanLeaveAndTheBarHoldsFive() {
        var choice = PhoneBarChoice()
        // A sixth place: by its action, dragged to the top, and dragged between More and the heading.
        let refused = [
            choice.setInBar(.search, true), choice.moveRow(from: 7, to: 0), choice.moveRow(from: 7, to: 6),
            choice.move(.favorites, up: true),
        ]
        #expect(!refused.contains(true) && choice.bar == standard)
        // Notes dragged below the heading, and back to its place.
        let out = choice.moveRow(from: 2, to: 7)
        #expect(out && choice.bar == [.home, .today, .tasks, .journals])
        #expect(choice.others.first == .notes)
        #expect(choice.more(hasHomePage: true, dailyNotes: true) == [.notes])
        #expect(PhoneBarChoice(stored: choice.stored) == choice)
        let back = choice.moveRow(from: 6, to: 2)
        #expect(back && choice.bar == standard)
        let removed = choice.setInBar(.notes, false)
        #expect(removed && !choice.bar.contains(.notes))
    }

    @Test func anEmptyBarIsNotTheSameAsNoChoice() {
        var choice = PhoneBarChoice()
        for place in standard {
            let removed = choice.setInBar(place, false)
            #expect(removed)
        }
        #expect(choice.bar.isEmpty && choice.rows.prefix(2) == [.more, .othersHeading])
        #expect(choice.more(hasHomePage: true, dailyNotes: true) == standard)
        // Not empty, which is no choice; an older version knows no such place and shows the bar of the start.
        #expect(choice.stored == "none" && AppPlace(key: choice.stored) == nil)
        let stored = PhoneBarChoice(stored: choice.stored)
        #expect(stored == choice && stored != PhoneBarChoice())
        // The first place comes back over the heading.
        let back = choice.move(.home, up: true)
        #expect(back && choice.bar == [.home] && choice.stored == "home")
    }

    /// Every set of at most five places, the empty one too: it comes back as stored, and what the page of the settings
    /// says about a place outside the bar (in Notes or in More) is true.
    @Test func everyChoiceIsStoredAndReachesEveryPlace() {
        let all = AppPlace.allCases
        var count = 0
        for bits in 0..<(1 << all.count) where bits.nonzeroBitCount <= PhoneBarChoice.limit {
            var choice = PhoneBarChoice(stored: "none")
            for index in all.indices.reversed() where bits & (1 << index) != 0 { choice.setInBar(all[index], true) }
            count += 1
            #expect(choice.bar.count == bits.nonzeroBitCount)
            #expect(PhoneBarChoice(stored: choice.stored) == choice)
            let more = choice.more(hasHomePage: true, dailyNotes: true)
            #expect(more == choice.others.filter { NotesSection(place: $0) == nil }, "\(choice.stored)")
            #expect(Set(choice.bar + choice.others) == Set(all))
        }
        #expect(count == 638)
    }

    /// Notes opens from More, and the bar marks the item of its list, otherwise More (`nil`).
    @Test func notesWithoutItsItemInTheBar() {
        for (stored, marked) in [("none", nil), ("today,tasks", nil), ("favorites,today", AppPlace.favorites)] {
            let bar = PhoneBarChoice(stored: stored).bar
            var strip = NotesStrip()
            let opened = strip.tap(.notes, on: .tasks, bar: bar)
            #expect(opened == .notesAsLeft && strip.selected == .files)
            #expect(strip.marked(on: .notes, bar: bar) == nil)
            strip.select(.favorites)
            #expect(strip.marked(on: .notes, bar: bar) == marked)
        }
    }

    @Test func rowsMoveWithinTheBarAndOutOfIt() {
        var choice = PhoneBarChoice()
        let step1 = choice.moveRow(from: 3, to: 0)
        #expect(step1)
        #expect(choice.bar == [.tasks, .home, .today, .notes, .journals])
        // Between More and the heading it is the last one of the bar.
        let last = choice.moveRow(from: 0, to: 6)
        #expect(last)
        #expect(choice.bar == [.home, .today, .notes, .journals, .tasks])
        // Below the heading: out of the bar.
        let step2 = choice.moveRow(from: 4, to: 7)
        #expect(step2)
        #expect(choice.bar == [.home, .today, .notes, .journals])
        // From the others into the place between Home and Today.
        let search = choice.rows.firstIndex(of: .place(.search))
        let step3 = choice.moveRow(from: search ?? 0, to: 1)
        #expect(step3)
        #expect(choice.bar == [.home, .search, .today, .notes, .journals])
        for fixed in [5, 6] {
            let moved = choice.moveRow(from: fixed, to: 0)
            #expect(!moved)
        }
    }

    @Test func theStepsOfVoiceOverCrossMoreAndTheHeading() {
        var choice = PhoneBarChoice()
        let step4 = choice.move(.journals, up: false)
        #expect(step4)
        #expect(choice.bar == [.home, .today, .notes, .tasks])
        let step5 = choice.move(.journals, up: true)
        #expect(step5)
        #expect(choice.bar == standard)
        let down = choice.move(.notes, up: false)
        #expect(down && choice.bar == [.home, .today, .tasks, .notes, .journals])
        let bottom = choice.move(.search, up: false)
        #expect(!bottom)
        let step6 = choice.move(.today, up: true)
        #expect(step6)
        #expect(choice.bar.prefix(2) == [.today, .home])
        let top = choice.move(.today, up: true)
        #expect(!top)
    }

    @Test func whatTheVaultCannotShowIsNowhere() {
        let choice = PhoneBarChoice(stored: "home,notes,tasks")
        #expect(choice.bar(hasHomePage: false, dailyNotes: false) == [.notes, .tasks])
        #expect(choice.more(hasHomePage: false, dailyNotes: false) == [.journals])
        #expect(choice.more(hasHomePage: true, dailyNotes: true) == [.today, .journals])
    }

    @Test func everyPlaceHasItsOwnKey() {
        for place in AppPlace.allCases { #expect(AppPlace(key: place.key) == place) }
        #expect(AppPlace.views.key == "views")
    }

    /// A bar stored before Views was a place stays as it is; the settings offer Views, More leaves it to the strip.
    @Test func viewsCanBeAddedToAnOldChoice() {
        var choice = PhoneBarChoice(stored: "today,notes,tasks,search")
        #expect(choice.bar == [.today, .notes, .tasks, .search])
        #expect(choice.others.contains(.views))
        #expect(!choice.more(hasHomePage: true, dailyNotes: true).contains(.views))
        let added = choice.setInBar(.views, true)
        #expect(added && choice.stored == "today,notes,tasks,search,views")
        #expect(PhoneBarChoice(stored: choice.stored) == choice)
    }
}
