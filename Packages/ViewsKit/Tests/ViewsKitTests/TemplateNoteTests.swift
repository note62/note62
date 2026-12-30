import Foundation
import TasksKit
import Testing

@testable import ViewsKit

/// The views of notes leave the templates out (#1535), unless their source is the folder of the templates.
@Suite struct TemplateNoteTests {
    private func vault(templates: String = "Templates") throws -> TestVault {
        let env = try TestVault(copyingFixture: false)
        let person = "---\ntype: person\nstatus: open\ntags: [people]\n---\n"
        for path in [
            "\(templates)/Person.md", "\(templates)/Work/Client.md", "People/Jane Doe.md", "People/Work/John Roe.md",
            "Templates of Mine/Ann Poe.md",
        ] { try env.write(path, person) }
        return env
    }

    private func table(_ env: TestVault, _ source: String?) async throws -> [String] {
        let source = source.map { "source: \($0)\n" } ?? ""
        let definition = try parseDefinition("type: table\n\(source)columns: [path]\nfilter: type = person")
        guard case .table(let table) = try await env.engine().evaluate(definition) else { return [] }
        return table.rows.map(\.path).sorted()
    }

    private let people = ["People/Jane Doe.md", "People/Work/John Roe.md", "Templates of Mine/Ann Poe.md"]

    @Test func aTableOfPeopleHasNoTemplate() async throws {
        let env = try vault()
        #expect(try await table(env, nil) == people)
        #expect(try await table(env, "tag:people") == people)
        #expect(try await table(env, "folder:People") == Array(people.prefix(2)))
    }

    @Test func aViewOfTheTemplatesShowsThem() async throws {
        let env = try vault()
        #expect(try await table(env, "folder:Templates") == ["Templates/Person.md", "Templates/Work/Client.md"])
        #expect(try await table(env, "folder:Templates/Work") == ["Templates/Work/Client.md"])
    }

    @Test func aFolderAboveTheTemplatesStillLeavesThemOut() async throws {
        let env = try vault(templates: "People/Forms")
        try env.write(".note62/settings.json", #"{"templatesFolder": "People/Forms"}"#)
        #expect(try await table(env, "folder:People") == Array(people.prefix(2)))
        #expect(try await table(env, "folder:People/Forms").count == 2)
        // Another folder in the settings counts from the next reading on.
        try env.write(".note62/settings.json", #"{"templatesFolder": "People/Work"}"#)
        #expect(
            try await table(env, "folder:People")
                == ["People/Forms/Person.md", "People/Forms/Work/Client.md", "People/Jane Doe.md"])
    }

    @Test func aBoardOfNotesHasNoTemplate() async throws {
        let env = try vault()
        let definition = try parseDefinition("type: kanban\nitems: notes\nby: status")
        guard case .kanban(let board) = try await env.engine().evaluate(definition) else {
            Issue.record("not a kanban")
            return
        }
        #expect(board.cardCount == people.count)
    }

    @Test func aCalendarTakesNoTemplateForADailyNote() async throws {
        let env = try vault(templates: "Journal/Forms")
        try env.write(".note62/settings.json", #"{"templatesFolder": "Journal/Forms"}"#)
        try env.write("Journal/Forms/2026-07-14.md", "")
        try env.write("Journal/2026-07-15.md", "")
        let first = try #require(TaskDate(year: 2026, month: 7, day: 1))
        let last = try #require(TaskDate(year: 2026, month: 7, day: 31))
        let definition = try parseDefinition("type: calendar\ndaily: Journal")
        let result = try await env.engine().evaluate(definition, calendarRange: first...last)
        guard case .calendar(let calendar) = result else {
            Issue.record("not a calendar")
            return
        }
        #expect(calendar.days.compactMap(\.dailyNote) == ["Journal/2026-07-15.md"])
    }
}
