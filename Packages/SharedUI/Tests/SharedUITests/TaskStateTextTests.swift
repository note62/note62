import Foundation
import Testing
import ViewsKit

@testable import SharedUI

/// "Open" and "Done" are a button and the state of a task: the states have texts of their own in the catalogs.
@Suite struct TaskStateTextTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// The text of a key in a language; `nil` when the catalog of the target does not have the key.
    private static func text(_ key: String, _ language: String, in target: String) throws -> String? {
        let url = root.appendingPathComponent("Apps/\(target)/Localizable.xcstrings")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let entry = (object?["strings"] as? [String: Any])?[key] as? [String: Any]
        let localization = (entry?["localizations"] as? [String: Any])?[language] as? [String: Any]
        return (localization?["stringUnit"] as? [String: Any])?["value"] as? String
    }

    /// The lane of the open tasks was "Otevřít" in Czech, the text of the button.
    @Test(arguments: ["Note62-macOS", "Note62-iOS"])
    func theNamesOfGroupsOfTasksAreNotTheTextsOfButtons(target: String) throws {
        #expect(try Self.text("task.group.open", "cs", in: target) == "Otevřené")
        #expect(try Self.text("task.group.done", "cs", in: target) == "Hotové")
        #expect(try Self.text("task.group.open", "en", in: target) == "Open")
        #expect(try Self.text("task.group.done", "en", in: target) == "Done")
        #expect(try Self.text("task.state.done", "cs", in: target) == "Hotovo")
        #expect(try Self.text("Open", "cs", in: target) == "Otevřít")
    }

    @Test func theWidgetReadsTheStateOfATask() throws {
        #expect(try Self.text("task.state.open", "cs", in: "Note62-iOS-Widgets") == "Nesplněno")
        #expect(try Self.text("task.state.open", "en", in: "Note62-iOS-Widgets") == "Open")
    }

    /// "Clear" empties a recorded shortcut; the button of the filters has a text of its own.
    @Test func theButtonOfTheFiltersHasATextOfItsOwn() throws {
        #expect(try Self.text("filters.clear", "cs", in: "Note62-macOS") == "Zrušit")
        #expect(try Self.text("filters.clear", "en", in: "Note62-macOS") == "Clear")
        #expect(try Self.text("Clear", "cs", in: "Note62-macOS") != nil)
    }

    /// The names come from the catalog of the app; without one they are English, never the key.
    @Test func lanesHaveNamesAndTheIdentifiersStay() {
        let lanes = ["open", "in-progress", "done", "cancelled", "postponed", "waiting"]
        #expect(
            lanes.map { ViewMessages.lane($0, by: .state) }
                == ["Open", "In Progress", "Done", "Cancelled", "Postponed", "waiting"])
        #expect(TaskViewTitle.string(.done) == "Done")
    }
}
