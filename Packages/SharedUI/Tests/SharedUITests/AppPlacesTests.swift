import Foundation
import Testing

@testable import SharedUI

@Suite struct AppPlacesTests {
    @Test func theBarOfTheStartAndTheRestHaveTheirOrder() {
        #expect(
            AppPlace.shown(hasHomePage: true, dailyNotes: true) == [.home, .today, .notes, .tasks, .journals])
        #expect(AppPlace.outsideBar == [.favorites, .search, .recent, .tags, .views])
    }

    @Test func homeAndTodayOnlyWhenTurnedOn() {
        #expect(AppPlace.shown(hasHomePage: false, dailyNotes: false) == [.notes, .tasks, .journals])
        #expect(AppPlace.shown(hasHomePage: false, dailyNotes: true).first == .today)
        #expect(AppPlace.shown(hasHomePage: true, dailyNotes: false).prefix(2) == [.home, .notes])
        #expect(AppPlace.home.available(hasHomePage: false, dailyNotes: true) == .notes)
        #expect(AppPlace.today.available(hasHomePage: true, dailyNotes: false) == .notes)
        for place in AppPlace.outsideBar + [.journals, .tasks] {
            #expect(place.available(hasHomePage: false, dailyNotes: false) == place)
        }
    }

    /// Every bar there can be, also an empty one and one without Notes (#1727).
    private var bars: [[AppPlace]] {
        let all = AppPlace.allCases
        return (0..<(1 << all.count)).map { bits in all.indices.filter { bits & (1 << $0) != 0 }.map { all[$0] } }
            .filter { $0.count <= PhoneBarChoice.limit }
    }

    @Test func noPlaceGetsLostWhateverIsInTheBar() {
        #expect(bars.count == 638)
        for (home, daily) in [(true, true), (true, false), (false, true), (false, false)] {
            for bar in bars {
                let more = AppPlace.more(bar: bar, hasHomePage: home, dailyNotes: daily)
                let missing = AppPlace.allCases.filter { place in
                    place.isOffered(hasHomePage: home, dailyNotes: daily)
                        && !bar.contains(place) && !more.contains(place) && NotesSection(place: place) == nil
                }
                #expect(missing.isEmpty, "\(bar)")
                // The strip can be reached too.
                #expect(bar.contains(.notes) != more.contains(.notes), "\(bar)")
                // Nothing is there twice, and nothing the vault does not have.
                let wrong = more.filter {
                    bar.contains($0) || NotesSection(place: $0) != nil
                        || !$0.isOffered(hasHomePage: home, dailyNotes: daily)
                }
                #expect(wrong.isEmpty, "\(bar)")
            }
        }
    }

    @Test func moreListsThePlacesInTheOrderOfTheApp() {
        let start = AppPlace.shown(hasHomePage: true, dailyNotes: true)
        #expect(AppPlace.more(bar: start, hasHomePage: true, dailyNotes: true).isEmpty)
        #expect(
            AppPlace.more(bar: [.favorites, .today, .tasks, .search], hasHomePage: false, dailyNotes: true)
                == [.notes, .journals])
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
