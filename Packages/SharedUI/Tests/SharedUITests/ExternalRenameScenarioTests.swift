import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A note or a folder is renamed or moved by another program (Finder, `git mv`, a shell) while the app has it open
/// (docs/01 "Soubory", docs/09 "Karty"; issue 182). The app cannot know where it went, so it must not lose text,
/// must not write the file back under the old name over somebody else's file, and must not rewrite anything on its own.
@MainActor
@Suite struct ExternalRenameScenarioTests {
    // MARK: - The open note

    @Test(.timeLimit(.minutes(1)))
    func aCleanNoteThatIsRenamedLeavesTheEditorAndTheNewNameOpensNormally() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\ntext\n")
        try folder.write("Other.md", "# Other\n")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        // The history of the tab is Other, A.
        session.open("Other.md")
        #expect(await eventually { session.openNote?.path == "Other.md" })
        _ = try #require(await openForEditing(session, "A.md"))

        try folder.move("A.md", "Renamed.md")

        #expect(await eventually { session.note == .failed(path: "A.md", .notFound) })
        #expect(session.openNote == nil)
        #expect(await eventually { session.root.item(at: "Renamed.md") != nil && session.root.item(at: "A.md") == nil })
        // The new name opens. Going back skips the old name (it is gone) and lands on the note before it.
        session.select("Renamed.md")
        #expect(await eventually { session.openNote?.path == "Renamed.md" })
        #expect(session.note == .loaded(path: "Renamed.md", text: "# A\ntext\n"))
        #expect(session.canGoBack)
        session.goBack()
        #expect(await eventually { session.openNote?.path == "Other.md" })
        session.goForward()
        #expect(await eventually { session.openNote?.path == "Renamed.md" })
        try await session.settle(folder)
        #expect(session.notePaths() == ["Other.md", "Renamed.md"])
    }

    @Test(.timeLimit(.minutes(1)))
    func typedTextOfARenamedNoteIsNotLostAndTheRenamedFileIsNotTouched() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\ntext\n")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type(" typed after the rename", in: note)

        try folder.move("A.md", "Renamed.md")
        #expect(await eventually { session.note == .failed(path: "A.md", .notFound) })
        #expect(session.openNote === note, "the editor is kept, its text is not thrown away")

        // The user saves: the text goes to disk and the renamed file keeps what it had.
        note.saveNow()
        #expect(await eventually { note.status == .saved })
        try await session.settle(folder)
        #expect(try folder.readText("Renamed.md") == "# A\ntext\n")
        let written = try folder.readText("A.md")
        #expect(written == "# A\ntext\n typed after the rename\n")
        #expect(note.conflict == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFolderThatIsMovedWhileANoteInsideIsTypedInKeepsEverything() async throws {
        let folder = try TempFolder()
        try folder.write("Projects/Plan.md", "# Plan\n")
        try folder.write("Projects/Other.md", "other\n")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        session.reveal("Projects/Plan.md")
        let (note, buffer) = try #require(await openForEditing(session, "Projects/Plan.md"))
        buffer.type("typed", in: note)

        try folder.move("Projects", "Archive")
        #expect(await eventually { session.root.item(at: "Archive/Plan.md") != nil })
        #expect(await eventually { session.note == .failed(path: "Projects/Plan.md", .notFound) })
        #expect(session.openNote === note)
        #expect(try folder.readText("Archive/Plan.md") == "# Plan\n")
        #expect(try folder.readText("Archive/Other.md") == "other\n")

        // Saving puts the typed text back where the editor thinks the note is: a new file, the moved ones are untouched.
        note.saveNow()
        #expect(await eventually { note.status == .saved })
        #expect(try folder.readText("Projects/Plan.md") == "# Plan\ntyped\n")
        try await session.settle(folder)
        #expect(try folder.readText("Archive/Plan.md") == "# Plan\n")
        #expect(try folder.readText("Archive/Other.md") == "other\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func twoNotesThatSwapNamesAreLoadedAsTheyAreNow() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# I am A\n")
        try folder.write("B.md", "# I am B\n")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))

        try folder.move("A.md", "Tmp.md")
        try folder.move("B.md", "A.md")
        try folder.move("Tmp.md", "B.md")

        #expect(await eventually { buffer.text == "# I am B\n" })
        #expect(note.conflict == nil)
        try await session.settle(folder)
        #expect(try folder.readText("A.md") == "# I am B\n")
        #expect(try folder.readText("B.md") == "# I am A\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func aTabWhoseNoteWasRenamedShowsThatItIsGoneAndWritesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        #expect(await eventually { session.openNote?.path == "B.md" })
        let tabOfB = try #require(session.activeTabID)
        let tabOfA = try #require(session.tabs.first { $0.path == "A.md" }?.id)
        session.activateTab(tabOfA)
        #expect(await eventually { session.openNote?.path == "A.md" })

        // B is renamed while its tab is in the background.
        try folder.move("B.md", "B renamed.md")
        #expect(await eventually { session.root.item(at: "B.md") == nil })

        session.activateTab(tabOfB)
        #expect(await eventually { session.note == .failed(path: "B.md", .notFound) })
        #expect(session.openNote == nil)
        try await session.settle(folder)
        #expect(session.notePaths() == ["A.md", "B renamed.md"], "opening the tab did not create anything")
        #expect(try folder.readText("B renamed.md") == "# B\n")
        // The other tab and its note are fine.
        session.activateTab(tabOfA)
        #expect(await eventually { session.openNote?.path == "A.md" })
        #expect(session.tabs.count == 2)
    }

    // MARK: - Notes that link to it

    @Test(.timeLimit(.minutes(1)))
    func aRenameOutsideTheAppRewritesNoLinkAndKeepsTheIdentityOfTheNote() async throws {
        let folder = try TempFolder()
        try folder.write("Target.md", "# Target\n\n- [ ] a task @2026-12-24\n")
        let linker = "---\ntitle: Linker\n---\nSee [[Target]] and [text](Target.md)\r\n"
        try folder.write("Linker.md", linker)
        let session = try await scenarioSession(folder, index: true)
        defer { session.stop() }
        let index = try #require(session.index)
        let before = try #require(try await index.note(atPath: "Target.md"))
        let beforeTasks = try await index.tasks(inNote: before.id).map(\.task.source)
        #expect(beforeTasks.count == 1, "the note has its task in the index")
        #expect(try await index.backlinks(to: before.id).count == 2)

        try folder.makeFolder("Elsewhere")
        try folder.move("Target.md", "Elsewhere/Moved.md")

        #expect(
            await eventuallyQuery { (try? await index.note(atPath: "Elsewhere/Moved.md"))?.id == before.id },
            "the same note under its new path (the identity follows the move)")
        #expect(try await index.note(atPath: "Target.md") == nil)
        // Links that pointed at the old name no longer resolve, and nothing was rewritten behind the user's back.
        #expect(await eventuallyQuery { (try? await index.unresolvedLinks().count) == 2 })
        try await session.settle(folder)
        #expect(try folder.readText("Linker.md") == linker)
        // The tasks of the note are still its tasks.
        #expect(try await index.tasks(inNote: before.id).map(\.task.source) == beforeTasks)
        #expect(beforeTasks.count == 1)

        // The name comes back: the links work again.
        try folder.move("Elsewhere/Moved.md", "Target.md")
        #expect(await eventuallyQuery { (try? await index.unresolvedLinks().count) == 0 })
        #expect(try await index.note(atPath: "Target.md")?.id == before.id)
        #expect(try await index.backlinks(to: before.id).count == 2)
    }
}
