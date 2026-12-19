import Foundation
import Testing

@testable import SharedUI

/// #848: "Edit Agent Instructions" opens AGENTS.md in the editor, not in the preview.
@Suite @MainActor struct OpenForEditingTests {
    @Test func openingForEditingAsksTheWindowForTheEditorAndOpensTheNote() async throws {
        let folder = try TempFolder()
        try folder.write("AGENTS.md", "Rules\n")
        let session = try await makeSession(folder)
        #expect(session.editorRequestCount == 0)
        session.openForEditing("AGENTS.md")
        #expect(session.editorRequestCount == 1)
        #expect(await eventually { session.openNotePath == "AGENTS.md" })
        session.stop()
    }

    @Test func aNoteThatIsOpenAlreadyLeavesNoRequestForTheNextNote() async throws {
        let folder = try TempFolder()
        try folder.write("AGENTS.md", "Rules\n")
        let session = try await makeSession(folder)
        session.open("AGENTS.md")
        #expect(await eventually { session.openNotePath == "AGENTS.md" })
        session.openForEditing("AGENTS.md")
        #expect(session.editorRequestCount == 0)
        session.stop()
    }

    @Test func aNoteInAnotherTabKeepsTheRequestBecauseItIsShownAgain() async throws {
        let folder = try TempFolder()
        try folder.write("AGENTS.md", "Rules\n")
        try folder.write("Other.md", "Other\n")
        let session = try await makeSession(folder)
        session.open("AGENTS.md")
        #expect(await eventually { session.openNotePath == "AGENTS.md" })
        session.open("Other.md", inNewTab: true)
        #expect(await eventually { session.openNotePath == "Other.md" })
        let before = session.noteOpenCount
        session.openForEditing("AGENTS.md")
        #expect(session.noteOpenCount == before + 1)
        #expect(session.editorRequestCount == 1)
        session.stop()
    }

    @Test func aPlainOpenDoesNotAskForTheEditor() async throws {
        let folder = try TempFolder()
        try folder.write("AGENTS.md", "Rules\n")
        let session = try await makeSession(folder)
        session.open("AGENTS.md")
        #expect(session.editorRequestCount == 0)
        session.stop()
    }

    @Test func theModeIsKeptUnderOneKey() {
        #expect(ViewMode.storageKey == "viewMode")
    }
}
