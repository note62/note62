import Testing

@testable import SharedUI

@Suite struct AppPlacesTests {
    @Test func allPlacesWithHomePageAndDailyNotes() {
        #expect(
            AppPlace.shown(hasHomePage: true, dailyNotes: true) == [.home, .today, .notes, .tasks, .tags, .search])
    }

    @Test func homeAndTodayAreLeftOutWhenTheyCannotBeOpened() {
        #expect(AppPlace.shown(hasHomePage: false, dailyNotes: false) == [.notes, .tasks, .tags, .search])
        #expect(AppPlace.shown(hasHomePage: false, dailyNotes: true).first == .today)
        #expect(AppPlace.shown(hasHomePage: true, dailyNotes: false).prefix(2) == [.home, .notes])
    }

    @Test func aPlaceHasOnlyTheCaptureThatBelongsToIt() {
        #expect(AppPlace.notes.capture == .newNote)
        #expect(AppPlace.tasks.capture == .newTask)
        for place in [AppPlace.home, .today, .tags, .search] {
            #expect(place.capture == nil)
        }
    }
}
