import Foundation
import Testing

@testable import SharedUI

@Suite struct AppPlacesTests {
    @Test func barAndMenuHaveTheirOrder() {
        #expect(
            AppPlace.shown(hasHomePage: true, dailyNotes: true) == [.home, .today, .notes, .tasks, .favorites])
        #expect(AppPlace.menu == [.journals, .search, .recent, .tags, .views])
    }

    @Test func homeAndTodayOnlyWhenTurnedOn() {
        #expect(AppPlace.shown(hasHomePage: false, dailyNotes: false) == [.notes, .tasks, .favorites])
        #expect(AppPlace.shown(hasHomePage: false, dailyNotes: true).first == .today)
        #expect(AppPlace.shown(hasHomePage: true, dailyNotes: false).prefix(2) == [.home, .notes])
        #expect(AppPlace.home.available(hasHomePage: false, dailyNotes: true) == .notes)
        #expect(AppPlace.today.available(hasHomePage: true, dailyNotes: false) == .notes)
        for place in AppPlace.menu + [.favorites, .tasks] {
            #expect(place.available(hasHomePage: false, dailyNotes: false) == place)
        }
    }

    @Test func secondTapGoesBackAndVisitedPlacesStay() {
        var visits = PlaceVisits()
        let toSearch = visits.choose(.search, active: .notes)
        let toFavorites = visits.choose(.favorites, active: .search)
        #expect(!toSearch && !toFavorites && visits.returns.isEmpty)
        let again = visits.choose(.favorites, active: .favorites)
        #expect(again)
        #expect(visits.returns == [.favorites: 1])
        #expect(visits.visited == [.notes, .search, .favorites])
    }

    @Test func onlySearchAndTagsComeBackAfterARestart() {
        for place in AppPlace.allCases {
            let restored = AppPlace(stored: place.stored)
            #expect(restored == ([.search, .tags].contains(place) ? place : nil))
        }
        #expect(AppPlace(stored: "") == nil)
        let id = UUID()
        let state = SceneRestoration(storedVault: id.uuidString, storedNote: "", storedPlace: "tags")
        #expect(state?.place == .tags)
        #expect(SceneRestoration(storedVault: id.uuidString, storedNote: "")?.place == nil)
    }

    @Test func aPlaceHasOnlyTheCaptureThatBelongsToIt() {
        #expect(AppPlace.notes.capture == .newNote)
        #expect(AppPlace.tasks.capture == .newTask)
        for place in [AppPlace.home, .today, .journals, .favorites, .search, .recent, .tags, .views] {
            #expect(place.capture == nil)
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
