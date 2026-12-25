import AppKit
import Foundation
import Testing

@testable import SharedUI

/// The rail of the iPad (#1229). No window is opened.
@Suite struct TabletRailTests {
    @Test func homeAndTodayAreThereOnlyWithTheirNotes() {
        #expect(
            RailItem.places(hasHomePage: true, dailyNotes: true)
                == [.home, .today, .notes, .tasks, .tags, .search, .favorites, .views])
        #expect(
            RailItem.places(hasHomePage: false, dailyNotes: false)
                == [.notes, .tasks, .tags, .search, .favorites, .views])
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
        #expect(withColumn == [.notes, .tasks, .tags, .search, .favorites, .views])
    }

    @Test func theRailKeepsItsTouchTargets() {
        #expect(TabletRailMetrics.width(showsLabels: false) >= TabletRailMetrics.minItemHeight)
        #expect(TabletRailMetrics.width(showsLabels: true) > TabletRailMetrics.width(showsLabels: false))
        #expect(TabletRailMetrics.minItemHeight >= 44)
    }

    @Test func theBarOfTheNoteShowsTheFolderOfTheNote() {
        #expect(NoteFolderPath.text(ofNoteAt: "Projects/Garden/Spring plan.md") == "Projects / Garden")
        #expect(NoteFolderPath.text(ofNoteAt: "Start here.md") == "")
        #expect(NoteFolderPath.text(ofNoteAt: nil) == "")
    }

    /// Every label is in the catalog of the iOS app in both languages, and fits on one line.
    @Test(arguments: RailItem.allCases) func labelsFitInBothLanguages(item: RailItem) throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Apps/Note62-iOS/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let entry = try #require(strings[item.labelKey] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])

        for language in ["en", "cs"] {
            let localization = try #require(localizations[language] as? [String: Any])
            let unit = try #require(localization["stringUnit"] as? [String: Any])
            let text = try #require(unit["value"] as? String)
            let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            #expect(width <= TabletRailMetrics.labeledWidth - 4, "\(language): \(text)")
        }
    }
}
