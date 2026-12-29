import Foundation
import Testing

@testable import SharedUI

@MainActor
@Suite struct InlineRenameTests {
    /// With a locked note every rename shows the dialog (links in it cannot be changed), so only one test has it.
    private func vaultFolder(locked: Bool = false) throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Inbox.md", "See [[Garden]].\n")
        try folder.write("Garden.md", "# Garden\n")
        try folder.write("Alone.md", "# Alone\n")
        try folder.write("Work/Todo.md", "Todo\n")
        if locked { try folder.write("Secret.md.n62lock", "locked bytes") }
        return folder
    }

    @Test func onlyTheSecondClickWithoutSelectionKeysRenames() {
        #expect(InlineRenameModel.startsRename(clickCount: 2, extendsSelection: false))
        #expect(!InlineRenameModel.startsRename(clickCount: 1, extendsSelection: false))
        #expect(!InlineRenameModel.startsRename(clickCount: 3, extendsSelection: false))
        #expect(!InlineRenameModel.startsRename(clickCount: 2, extendsSelection: true))
    }

    @Test func aRenameThatTouchesNoLinkIsDoneByReturn() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let inline = InlineRenameModel()
        #expect(inline.begin("Alone.md", at: .tree, in: session) == .editing)
        #expect(inline.model(for: "Alone.md", at: .title, in: session) == nil)
        let field = try #require(inline.model(for: "Alone.md", at: .tree, in: session))
        #expect(field.name == "Alone")
        field.name = "Together"
        #expect(await inline.commit() == nil)
        #expect(inline.editing == nil)
        #expect(folder.exists("Together.md") && !folder.exists("Alone.md"))
    }

    @Test func aRenameThatChangesLinksGoesToTheDialogBeforeAnythingIsWritten() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let inline = InlineRenameModel()
        _ = inline.begin("Garden.md", at: .title, in: session)
        inline.editing?.name = "Orchard"
        let dialog = try #require(await inline.commit())
        guard case .preview = dialog.phase else {
            Issue.record("no preview: \(dialog.phase)")
            return
        }
        #expect(folder.exists("Garden.md") && !folder.exists("Orchard.md"))
    }

    @Test func aTakenNameIsReportedAsInTheDialog() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let inline = InlineRenameModel()
        _ = inline.begin("Alone.md", at: .tree, in: session)
        inline.editing?.name = "Garden"
        let dialog = try #require(await inline.commit())
        guard case .failed = dialog.phase else {
            Issue.record("no failure: \(dialog.phase)")
            return
        }
    }

    @Test func escapeAndAnUnchangedOrEmptyNameRenameNothing() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let inline = InlineRenameModel()
        _ = inline.begin("Alone.md", at: .tree, in: session)
        inline.editing?.name = "Other"
        inline.cancel()
        #expect(await inline.commit() == nil)

        _ = inline.begin("Alone.md", at: .tree, in: session)
        #expect(await inline.commit() == nil)
        #expect(inline.editing == nil)

        _ = inline.begin("Alone.md", at: .tree, in: session)
        inline.editing?.name = "  "
        #expect(await inline.commit() == nil)
        // Return keeps the field with an empty name, leaving it gives it up.
        let empty = try #require(inline.editing)
        #expect(await inline.focusLost(of: empty) == nil)
        #expect(inline.editing == nil)
        #expect(folder.exists("Alone.md"))
    }

    @Test func leavingTheFieldRenames() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let inline = InlineRenameModel()
        _ = inline.begin("Work", at: .tree, in: session)
        let field = try #require(inline.editing)
        field.name = "Projects"
        #expect(await inline.focusLost(of: field) == nil)
        #expect(folder.exists("Projects/Todo.md"))
    }

    /// The field that was closed reports its lost focus late: the next rename stays as it is.
    @Test func aClosedFieldLeavesTheNextRenameAlone() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let inline = InlineRenameModel()
        _ = inline.begin("Alone.md", at: .tree, in: session)
        let old = try #require(inline.editing)
        _ = inline.begin("Work", at: .tree, in: session)
        inline.editing?.name = "Projects"
        #expect(await inline.focusLost(of: old) == nil)
        #expect(inline.editing?.path == "Work")
        #expect(folder.exists("Work/Todo.md"))
    }

    @Test func aLockedNoteAsksForTheUnlockingFirst() async throws {
        let folder = try vaultFolder(locked: true)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let inline = InlineRenameModel()
        #expect(inline.begin("Secret.md.n62lock", at: .tree, in: session) == .needsUnlock)
        #expect(inline.editing == nil)
        #expect(inline.begin("", at: .tree, in: session) == .refused)
    }

    @Test func aFileThatOpensInAnotherAppIsNotRenamedByADoubleClick() async throws {
        let folder = try vaultFolder()
        try folder.write("archive.zip", "bytes")
        try folder.write("photo.png", "bytes")
        try folder.write("data.csv", "a,b\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let inline = InlineRenameModel()
        #expect(inline.begin("archive.zip", at: .tree, in: session) == .refused)
        #expect(inline.editing == nil)
        #expect(inline.begin("photo.png", at: .tree, in: session) == .editing)
        #expect(inline.begin("data.csv", at: .tree, in: session) == .editing)
    }

    @Test func theTitleMenuOfAPhoneOrTablet() {
        let note = NoteTitleMenuItems(hasNote: true, isDaily: false, showsPlaceName: false)
        #expect(note.rename && !note.days)
        #expect(note.actions == [.rename])
        let today = NoteTitleMenuItems(hasNote: true, isDaily: true, showsPlaceName: true)
        #expect(today.rename && today.days)
        #expect(today.actions == [.rename, .previousDay, .nextDay])
        #expect(NoteTitleMenuItems(hasNote: true, isDaily: false, showsPlaceName: true).isEmpty)
        #expect(NoteTitleMenuItems(hasNote: false, isDaily: false, showsPlaceName: false).actions.isEmpty)
    }
}
