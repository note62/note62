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

    @Test func theBarHasOnlyWhatBelongsToThePlace() {
        #expect(AppPlace.notes.barItems == [.sortNotes, .newNote])
        #expect(AppPlace.tasks.barItems == [.taskViews, .newTask])
        #expect(AppPlace.tags.barItems == [.sortTags])
        for place in [AppPlace.home, .today, .search] {
            #expect(place.barItems.isEmpty)
        }
    }

    @Test func theDotIsOnlyForWhatNeedsThePerson() {
        let quiet: [SyncIndicator] = [.off, .synced, .syncing]
        for indicator in quiet {
            #expect(!MenuSyncState(indicator: indicator, needsDecision: false).needsAttention)
        }
        let loud: [SyncIndicator] = [.error, .conflicts, .incomplete]
        for indicator in loud {
            #expect(MenuSyncState(indicator: indicator, needsDecision: false).needsAttention)
        }
    }

    @Test func aDecisionWinsOverTheIndicator() {
        let state = MenuSyncState(indicator: .off, needsDecision: true)
        #expect(state == .needsDecision)
        #expect(state.needsAttention)
    }
}
