import Foundation
import IconKit
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A note of the templates folder has its own icon and a label over it (#1535). The folder decides, not the note.
@MainActor
@Suite struct TemplateIconTests {
    private let person = "---\ntype: person\nemail:\n---\n# {{title}}\n\n- [ ] call\n"

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Templates/Person.md", person)
        try folder.write("Templates/Work/Meetings/Weekly.md", "# {{title}}\n")
        try folder.write("Templates/AGENTS.md", "Rules.\n")
        try folder.write("Templates/Habit.md", "---\nhabit: every day\n---\n")
        try folder.write("Templates/Prices.csv", "a,b\n1,2\n")
        try folder.write("Templates of Mine/Note.md", "Text.\n")
        try folder.write("Areas/Forms/Sheet.md", "Text.\n")
        try folder.write("Areas/People/Jane Doe.md", "---\ntype: person\n---\n")
        return folder
    }

    private func templates(_ session: VaultSession) -> [String] {
        let paths = [
            "Templates/Person.md", "Templates/Work/Meetings/Weekly.md", "Templates/Habit.md",
            "Templates of Mine/Note.md", "Areas/Forms/Sheet.md", "Areas/People/Jane Doe.md",
        ]
        return paths.filter { session.noteIcon(.note, atPath: $0) == .template }
    }

    @Test func theFolderWithItsSubfoldersDecides() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        #expect(
            templates(session) == [
                "Templates/Person.md", "Templates/Work/Meetings/Weekly.md", "Templates/Habit.md",
            ])
        let row = try #require(session.root.item(at: "Templates/Person.md"))
        #expect(session.noteIcon(of: row) == .template, "the tree")
        for icon in [AppIcon.lock, .agent, .table, .file] {
            #expect(session.noteIcon(icon, atPath: "Templates/Person.md") == icon)
        }
        let agents = try #require(session.root.item(at: "Templates/AGENTS.md"))
        #expect(session.noteIcon(of: agents) == .agent)
        let parent = try #require(session.root.item(at: "Templates"))
        #expect(session.noteIcon(of: parent) == .template, "the folder itself (#1536)")
        let nested = try #require(session.root.item(at: "Templates/Work"))
        #expect(session.noteIcon(of: nested) == .folder)
    }

    @Test func anotherFolderInTheSettingsShowsAtOnce() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        let before = session.menuWindowFavoritesKey(sort: "")
        try session.setTemplatesFolder("Areas/Forms")
        #expect(templates(session) == ["Areas/Forms/Sheet.md"])
        #expect(session.showsTemplateLabel(on: "Areas/Forms/Sheet.md"))
        #expect(!session.showsTemplateLabel(on: "Templates/Person.md"))
        #expect(session.menuWindowFavoritesKey(sort: "") != before, "the menu window reads its icons again")
        // The whole vault is no folder of templates.
        try session.setTemplatesFolder("")
        #expect(templates(session).isEmpty)
    }

    @Test func aMoveInOrOutShowsAtOnce() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        _ = await session.moveItems(["Areas/People/Jane Doe.md"], into: "Templates/Work")
        #expect(session.noteIcon(.note, atPath: "Templates/Work/Jane Doe.md") == .template)
        #expect(session.showsTemplateLabel(on: "Templates/Work/Jane Doe.md"))
        _ = await session.moveItems(["Templates/Person.md"], into: "Areas/People")
        #expect(session.noteIcon(.note, atPath: "Areas/People/Person.md") == .note)
        #expect(!session.showsTemplateLabel(on: "Areas/People/Person.md"))
    }

    @Test func onlyANoteHasTheLabel() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        #expect(session.showsTemplateLabel(on: "Templates/Person.md"))
        #expect(session.showsTemplateLabel(on: "Templates/AGENTS.md"))
        #expect(!session.showsTemplateLabel(on: "Templates/Prices.csv"))
        #expect(!session.showsTemplateLabel(on: "Areas/People/Jane Doe.md"))

        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Templates")
        let locked = "Templates/Person.md.n62lock"
        #expect(await eventually { session.root.item(at: locked) != nil })
        #expect(session.noteIcon(of: try #require(session.root.item(at: locked))) == .lock)
        #expect(session.showsTemplateLabel(on: locked))
    }
}
