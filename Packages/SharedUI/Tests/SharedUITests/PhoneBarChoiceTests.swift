import Testing

@testable import SharedUI

@Suite struct PhoneBarChoiceTests {
    private let standard: [AppPlace] = [.home, .today, .notes, .tasks, .journals]

    @Test func theBarOfTheStart() {
        let choice = PhoneBarChoice()
        #expect(choice.bar == standard)
        #expect(choice.menu == [.favorites, .search, .recent, .tags, .views])
        #expect(choice.bar(hasHomePage: false, dailyNotes: true) == [.today, .notes, .tasks, .journals])
        #expect(choice.bar(hasHomePage: true, dailyNotes: false) == [.home, .notes, .tasks, .journals])
        #expect(choice.bar(hasHomePage: false, dailyNotes: false) == [.notes, .tasks, .journals])
        for (home, daily) in [(true, true), (true, false), (false, true), (false, false)] {
            #expect(choice.more(hasHomePage: home, dailyNotes: daily).isEmpty)
        }
        #expect(choice.rows.count == AppPlace.allCases.count + 1)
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
        ("tasks,search", [.tasks, .search, .notes]),
        ("home,today,tasks,favorites,search", [.home, .today, .tasks, .favorites, .notes]),
        ("home,today,tasks,favorites,search,recent,notes", [.home, .today, .tasks, .favorites, .notes]),
        ("notes,home,today,tasks,favorites,search", [.notes, .home, .today, .tasks, .favorites]),
    ])
    func aStoredChoiceOfAnotherVersionFallsBack(stored: String, bar: [AppPlace]) {
        #expect(PhoneBarChoice(stored: stored).bar == bar)
    }

    @Test func notesStaysAndTheBarHoldsFive() {
        var choice = PhoneBarChoice()
        let full = choice.setInBar(.search, true)
        let without = choice.setInBar(.notes, false)
        // Notes dragged below the heading of the menu, and a sixth place dragged into the full bar.
        let notesOut = choice.moveRow(from: 2, to: 6)
        let sixth = choice.moveRow(from: 6, to: 0)
        #expect(!full && !without && !notesOut && !sixth)
        #expect(choice.bar == standard)
    }

    @Test func rowsMoveWithinTheBarAndOutOfIt() {
        var choice = PhoneBarChoice()
        let step1 = choice.moveRow(from: 3, to: 0)
        #expect(step1)
        #expect(choice.bar == [.tasks, .home, .today, .notes, .journals])
        // Below the heading: out of the bar.
        let step2 = choice.moveRow(from: 0, to: 6)
        #expect(step2)
        #expect(choice.bar == [.home, .today, .notes, .journals])
        // From the others into the place between Home and Today.
        let search = choice.rows.firstIndex(of: .place(.search))
        let step3 = choice.moveRow(from: search ?? 0, to: 1)
        #expect(step3)
        #expect(choice.bar == [.home, .search, .today, .notes, .journals])
        let heading = choice.moveRow(from: 5, to: 0)
        #expect(!heading)
    }

    @Test func theStepsOfVoiceOverCrossTheHeading() {
        var choice = PhoneBarChoice()
        let step4 = choice.move(.journals, up: false)
        #expect(step4)
        #expect(choice.bar == [.home, .today, .notes, .tasks])
        let step5 = choice.setInBar(.journals, true)
        #expect(step5)
        #expect(choice.bar == standard)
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
        #expect(choice.menu.contains(.views))
        #expect(!choice.more(hasHomePage: true, dailyNotes: true).contains(.views))
        let added = choice.setInBar(.views, true)
        #expect(added && choice.stored == "today,notes,tasks,search,views")
        #expect(PhoneBarChoice(stored: choice.stored) == choice)
    }
}
