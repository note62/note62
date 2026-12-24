import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A note the person has just made opens in the editor with the caret, whatever "Open Notes In" says (#1202).
@MainActor
@Suite struct NewNoteModeTests {
    private func vault() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("Templates/Meeting.md", "agenda\n{{cursor}}\n")
        return folder
    }

    /// The mode of a window with the default "Preview" after `action`, which must open a note.
    private func mode(
        after action: () async throws -> Void, in session: VaultSession, rule: inout OpenedNoteModeRule
    ) async rethrows -> ViewMode {
        let before = session.noteOpenCount
        try await action()
        guard session.noteOpenCount != before else { return .preview }
        return rule.mode(
            current: .preview, choice: .preview, session: ObjectIdentifier(session),
            editorRequests: session.editorRequestCount)
    }

    /// `make` ends in the editor, and the note opened next follows the setting again.
    private func expectEditor(_ make: (VaultSession) async throws -> Void) async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        var rule = OpenedNoteModeRule()
        let made = try await mode(after: { try await make(session) }, in: session, rule: &rule)
        #expect(made == .editor)
        #expect(session.editorRequestCount == 1)
        let next = await mode(after: { session.open("A.md") }, in: session, rule: &rule)
        #expect(next == .preview)
        #expect(session.pendingCaret == nil)
    }

    @Test func aNewNote() async throws {
        try await expectEditor { _ = await $0.createNote(named: "New") }
    }

    @Test func aNewNoteWithText() async throws {
        try await expectEditor { _ = await $0.createNote(named: "New", text: "# New\n") }
    }

    @Test func aNewDiagram() async throws {
        try await expectEditor { _ = await $0.createDiagram(.mermaid, named: "Chart") }
    }

    @Test func aNoteFromATemplate() async throws {
        try await expectEditor { _ = await $0.createNote(fromTemplate: "Templates/Meeting.md", named: "Monday") }
    }

    @Test func theDialogOfANewNote() async throws {
        try await expectEditor {
            let model = $0.newItemModel(.note)
            model.name = "Dialog"
            _ = await model.create()
        }
    }

    @Test func aNoteMadeByAShortcutThatOpensIt() async throws {
        try await expectEditor { _ = try await $0.intentCreateNote(title: "Shortcut", text: "") }
    }

    @Test func aNewNoteFromTheMenuBar() async throws {
        try await expectEditor { session in
            let path = try #require(await session.createNote(named: "Menu", opening: false))
            #expect(session.editorRequestCount == 0)
            await session.openAfterRefresh(path, asNewNote: true)
        }
    }

    @Test func aNewDailyNote() async throws {
        try await expectEditor { session in
            try FileManager.default.createDirectory(
                at: session.vault.rootURL.appendingPathComponent("Journal"), withIntermediateDirectories: true)
            try session.vault.setFolderRole(.journal, to: "Journal")
            session.folderRolesDidChange()
            #expect(await session.openDailyNote() != nil)
        }
    }

    @Test func theCaretIsAtTheEndOfTheNewNote() async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await makeSession(folder)
        defer { session.stop() }
        _ = await session.createNote(named: "New", text: "# New\n")
        #expect(await eventually { session.openNote != nil && session.pendingCaret == nil })
        let buffer = CaretBuffer()
        try #require(session.openNote).editor.attach(buffer)
        #expect(buffer.caret == (buffer.text as NSString).length)
    }

    @Test func aNoteMadeInTheBackgroundDoesNotSwitchTheMode() async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await makeSession(folder)
        defer { session.stop() }
        _ = try await session.intentAddToInbox("From a shortcut")
        _ = await session.createNote(named: "Quiet", opening: false)
        #expect(session.editorRequestCount == 0)
        #expect(session.noteOpenCount == 0)
    }

    /// The phone: the tab that made the note is not on screen any more.
    @Test func aNoteOfAHiddenTabKeepsItsRequestAndCaretUntilShown() async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await makeSession(folder)
        defer { session.stop() }
        var parked: String?
        let hidden = OpenOwner(isActive: { false }, park: { path, _ in parked = path })
        _ = await OpenOwner.run(hidden) { await session.createNote(named: "Parked") }
        let path = try #require(parked)
        var rule = OpenedNoteModeRule()
        let other = await mode(after: { session.open("A.md") }, in: session, rule: &rule)
        #expect(other == .preview)
        let shown = await mode(after: { session.open(path) }, in: session, rule: &rule)
        #expect(shown == .editor)
        #expect(await eventually { session.openNote?.path == path && session.pendingCaret == nil })
        let buffer = CaretBuffer()
        try #require(session.openNote).editor.attach(buffer)
        #expect(buffer.caret != nil)
    }

    /// Two jobs of hidden tabs can each leave a note waiting.
    @Test func severalHiddenNotesEachKeepTheirRequestAndCaret() async throws {
        let folder = try vault()
        defer { withExtendedLifetime(folder) {} }
        let session = try await makeSession(folder)
        defer { session.stop() }
        var parked: [String] = []
        let hidden = OpenOwner(isActive: { false }, park: { path, _ in parked.append(path) })
        _ = await OpenOwner.run(hidden) { await session.createNote(named: "First") }
        _ = await OpenOwner.run(hidden) { await session.createNote(named: "Second") }
        try #require(parked.count == 2)
        var rule = OpenedNoteModeRule()
        let other = await mode(after: { session.open("A.md") }, in: session, rule: &rule)
        #expect(other == .preview)
        for path in parked {
            let shown = await mode(after: { session.open(path) }, in: session, rule: &rule)
            #expect(shown == .editor)
            #expect(await eventually { session.openNote?.path == path && session.pendingCaret == nil })
            let buffer = CaretBuffer()
            try #require(session.openNote).editor.attach(buffer)
            #expect(buffer.caret != nil)
        }
        let back = await mode(after: { session.open("A.md") }, in: session, rule: &rule)
        #expect(back == .preview)
    }
}
