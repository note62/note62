import Testing

@testable import SharedUI

@Suite struct PhoneBarChoiceTests {
    private let standard: [AppPlace] = [.home, .today, .notes, .tasks, .favorites]

    @Test func withoutAChoiceTheBarIsAsBefore() {
        let choice = PhoneBarChoice()
        #expect(choice.bar == standard)
        #expect(choice.menu == [.journals, .search, .recent, .tags, .views])
        #expect(choice.rows.count == AppPlace.allCases.count + 1)
    }

    @Test func aChoiceComesBackAsStored() {
        var choice = PhoneBarChoice()
        choice.setInBar(.home, false)
        choice.setInBar(.search, true)
        #expect(PhoneBarChoice(stored: choice.stored) == choice)
        #expect(choice.bar == [.today, .notes, .tasks, .favorites, .search])
    }

    @Test(arguments: [
        ("nonsense", [AppPlace.home, .today, .notes, .tasks, .favorites]),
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
        #expect(choice.bar == [.tasks, .home, .today, .notes, .favorites])
        // Below the heading: out of the bar.
        let step2 = choice.moveRow(from: 0, to: 6)
        #expect(step2)
        #expect(choice.bar == [.home, .today, .notes, .favorites])
        // From the menu into the place between Home and Today.
        let search = choice.rows.firstIndex(of: .place(.search))
        let step3 = choice.moveRow(from: search ?? 0, to: 1)
        #expect(step3)
        #expect(choice.bar == [.home, .search, .today, .notes, .favorites])
        let heading = choice.moveRow(from: 5, to: 0)
        #expect(!heading)
    }

    @Test func theStepsOfVoiceOverCrossTheHeading() {
        var choice = PhoneBarChoice()
        let step4 = choice.move(.favorites, up: false)
        #expect(step4)
        #expect(choice.bar == [.home, .today, .notes, .tasks])
        let step5 = choice.move(.favorites, up: true)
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
        #expect(choice.menu(hasHomePage: false, dailyNotes: false) == [.journals])
        #expect(choice.menu(hasHomePage: true, dailyNotes: true).first == .today)
    }

    @Test func everyPlaceHasItsOwnKey() {
        for place in AppPlace.allCases { #expect(AppPlace(key: place.key) == place) }
        #expect(AppPlace.views.key == "views")
    }

    /// A bar stored before Views was a place stays as it is; the settings offer Views, the menu leaves it to the strip.
    @Test func viewsCanBeAddedToAnOldChoice() {
        var choice = PhoneBarChoice(stored: "today,notes,tasks,search")
        #expect(choice.bar == [.today, .notes, .tasks, .search])
        #expect(choice.menu.contains(.views))
        #expect(!choice.menu(hasHomePage: true, dailyNotes: true).contains(.views))
        let added = choice.setInBar(.views, true)
        #expect(added && choice.stored == "today,notes,tasks,search,views")
        #expect(PhoneBarChoice(stored: choice.stored) == choice)
    }
}
