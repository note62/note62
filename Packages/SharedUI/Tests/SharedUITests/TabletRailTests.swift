import AppKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The rail of the iPad (#1229). No window is opened.
@Suite struct TabletRailTests {
    @Test func homeAndTodayAreThereOnlyWithTheirNotes() {
        #expect(
            RailItem.places(hasHomePage: true, dailyNotes: true)
                == [.home, .today, .notes, .tasks, .journals, .tags, .search, .favorites, .recent, .views])
        #expect(
            RailItem.places(hasHomePage: false, dailyNotes: false)
                == [.notes, .tasks, .journals, .tags, .search, .favorites, .recent, .views])
    }

    /// Views is a place of the iPhone too, and every place has its item once.
    @Test func noItemIsThereTwice() {
        let items = RailItem.places(hasHomePage: true, dailyNotes: true)
        #expect(Set(items).count == items.count)
        #expect(Set(AppPlace.allCases.map(RailItem.init)) == Set(items))
    }

    @Test func syncIsThereOnlyForAVaultThatSynchronizes() {
        #expect(RailItem.bottom(hasSync: true) == [.sync, .settings])
        #expect(RailItem.bottom(hasSync: false) == [.settings])
    }

    @Test func thePlaceOfTheColumnAndTheShownNotesAreLit() {
        let lit = { (item: RailItem, column: ContentSection, home: Bool, today: Bool) in
            item.isLit(column: column, isHomeNoteShown: home, isTodaysNoteShown: today)
        }
        #expect(lit(.notes, .notes, false, false))
        #expect(!lit(.tasks, .notes, false, false))
        #expect(lit(.home, .notes, true, false))
        #expect(!lit(.home, .notes, false, true))
        #expect(lit(.today, .tasks, false, true))
        #expect(!lit(.settings, .notes, true, true))
    }

    @Test func onlyThePlacesWithAListHaveAColumn() {
        let withColumn = RailItem.allCases.filter { $0.column != nil }
        #expect(withColumn == [.notes, .tasks, .journals, .tags, .search, .favorites, .recent, .views])
    }

    @Test func theRailKeepsItsTouchTargets() {
        #expect(TabletRailMetrics.width(showsLabels: false) >= TabletRailMetrics.minItemHeight)
        #expect(TabletRailMetrics.width(showsLabels: true) > TabletRailMetrics.width(showsLabels: false))
        #expect(TabletRailMetrics.minItemHeight >= 44)
    }

    @Test func theColumnIsBesideTheNoteInAWideLandscapeWindowOnly() {
        #expect(TabletColumnArrangement.isBeside(width: 1194, height: 834))
        #expect(!TabletColumnArrangement.isBeside(width: 834, height: 1194))
        #expect(!TabletColumnArrangement.isBeside(width: 1032, height: 1376))
        #expect(!TabletColumnArrangement.isBeside(width: 795, height: 700))
    }

    @Test func aColumnBesideTheNoteCanBeHidden() {
        #expect(TabletColumnArrangement.isOnScreen(beside: true, shown: false, hidden: false))
        #expect(!TabletColumnArrangement.isOnScreen(beside: true, shown: true, hidden: true))
        // In portrait only what slid the column in counts.
        #expect(TabletColumnArrangement.isOnScreen(beside: false, shown: true, hidden: true))
        #expect(!TabletColumnArrangement.isOnScreen(beside: false, shown: false, hidden: false))
    }

    @Test func choosingAPlaceBringsAHiddenColumnBack() {
        let stays = { (item: RailItem, beside: Bool) in
            TabletColumnArrangement.staysHidden(afterChoosing: item, hidden: true, beside: beside)
        }
        #expect(!stays(.notes, true))
        #expect(!stays(.tasks, true))
        #expect(stays(.home, true))
        #expect(stays(.settings, true))
        #expect(stays(.notes, false))
    }

    @Test func aTapOnAPlaceSlidesItsColumnInAndAgainOut() {
        let shown = { (item: RailItem, shown: Bool, section: ContentSection) in
            TabletColumnArrangement.isShown(afterChoosing: item, shown: shown, section: section)
        }
        #expect(shown(.notes, false, .notes))
        #expect(!shown(.notes, true, .notes))
        #expect(shown(.tasks, true, .notes))
        #expect(!shown(.home, true, .notes))
        #expect(!shown(.settings, true, .notes))
    }

    /// Tasks in the rail shows Today from every other state of its column (#1330); only while Today is there the tap
    /// hides a column over the note again.
    @Test func aTapOnTasksShowsTodayFromEveryOtherState() {
        let isShown = { (place: TasksPlace) in
            TabletColumnArrangement.isShown(afterChoosing: .tasks, shown: true, section: .tasks, tasks: place)
        }
        #expect(!isShown(TasksPlace()))
        let others = TaskViewKind.listed.dropFirst().map(TasksRoute.view) + [.habit("Habits/Reading.md")]
        for path in others.map({ [$0] }) + [[]] {
            var place = TasksPlace()
            place.path = path
            #expect(isShown(place), "\(path)")
            place.showToday()
            #expect(place.path == [.view(.today)] && !isShown(place))
        }
    }

    @Test func aResizedWindowKeepsTheNoteOrThePlace() {
        #expect(TabletResize.place(for: .tasks, showsNote: true) == .notes)
        #expect(TabletResize.place(for: .tasks, showsNote: false) == .tasks)
        #expect(TabletResize.place(for: .views, showsNote: false) == .notes)
        #expect(TabletResize.place(for: .journals, showsNote: false) == .journals)
        // The lists of the strip: in Notes, and back in the column as the same list.
        for list in NotesSection.allCases {
            let column = list.column
            #expect(TabletResize.place(for: column, showsNote: false) == .notes)
            #expect(NotesSection(column: column) == list)
            #expect(TabletResize.section(for: .notes, list: list) == column)
        }
        #expect(NotesSection(column: .tasks) == nil && NotesSection(column: .journals) == nil)
        #expect(TabletResize.section(for: .notes, list: .views) == .views)
        #expect(TabletResize.section(for: .journals, list: .recent) == .journals)
        #expect(TabletResize.section(for: .today, list: .favorites) == nil)
    }

    @Test func theBarOfTheNoteShowsTheFolderOfTheNote() {
        #expect(NoteFolderPath.text(ofNoteAt: "Projects/Garden/Spring plan.md") == "Projects / Garden")
        #expect(NoteFolderPath.text(ofNoteAt: "Start here.md") == "")
        #expect(NoteFolderPath.text(ofNoteAt: nil) == "")
    }

    /// Every label is in the catalog of the iOS app in every language, and fits on one line. English and
    /// Czech fit in full size; a longer language may be drawn smaller, by 15 % at most (docs/09).
    @Test(arguments: RailItem.allCases) func labelsFitInEveryLanguage(item: RailItem) throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Apps/Note62-iOS/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let entry = try #require(strings[item.labelKey] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])

        for language in TextLanguage.allCases.map(\.rawValue) {
            let localization = try #require(localizations[language] as? [String: Any])
            let unit = try #require(localization["stringUnit"] as? [String: Any])
            let text = try #require(unit["value"] as? String)
            let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            let scale = ["en", "cs"].contains(language) ? 1 : 0.85
            #expect(width * scale <= TabletRailMetrics.labeledWidth - 4, "\(language): \(text)")
        }
    }
}
