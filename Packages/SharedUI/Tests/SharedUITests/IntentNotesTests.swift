import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The notes Shortcuts and Siri know by name (docs/10): which are offered, how they are found again and what may be
/// written into them.
@MainActor
@Suite struct IntentNotesTests {
    private func mark(_ folder: TempFolder, _ path: String) throws {
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent(path), withIntermediateDirectories: true)
        try LockedFolderStorage(vaultRoot: folder.url).mark(path)
    }

    private func titles(_ notes: [IntentNote]) -> [String] { notes.map(\.title) }

    @Test func anIdentifierSurvivesTheWayThroughShortcuts() throws {
        let vault = UUID()
        for id in [
            IntentNoteID.stable(vault: vault, id: "a:b|c d"), .path(vault: vault, path: "Folder: x/Note.md"),
        ] {
            #expect(IntentNoteID(id.string) == id)
        }
        for text in ["", "x", vault.uuidString, vault.uuidString + ":id:", vault.uuidString + ":other:a"] {
            #expect(IntentNoteID(text) == nil)
        }
    }

    @Test func notesAreFoundByTitleAliasAndFileNameTheBestFirst() async throws {
        let folder = try TempFolder()
        try folder.write("Garden/Plants.md", "# Plants\n")
        try folder.write("Garden/care.md", "---\naliases: [Watering]\n---\n# Plant care\n")
        try folder.write("Other.md", "# Other\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(titles(await session.intentNotes(matching: "plants")).first == "Plants")
        #expect(titles(await session.intentNotes(matching: "watering")) == ["Plant care"])
        #expect(await session.intentNotes(matching: "zzzz").isEmpty)
        #expect(await session.intentNotes(matching: "plants").first?.folder == "Garden")
        #expect(Set(titles(await session.intentNotes(matching: ""))) == ["Plants", "Plant care", "Other"])
        #expect(await session.intentNotes(matching: "", limit: 2).count == 2)
    }

    @Test func protectedHiddenAndExcludedNotesAreNeverOffered() async throws {
        let folder = try TempFolder()
        try folder.write("Open.md", "# Open\n")
        try folder.write("Private/Plain left behind.md", "# Secret\n")
        try folder.write("Journal/2026-12-01.md", "# Diary\n")
        try folder.write("Away/Out.md", "# Out\n")
        try folder.write("Sealed.md.n62lock", "x")
        try folder.write("Drawing.mmd", "graph TD\n")
        try mark(folder, "Private")
        try mark(folder, "Journal")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let excluding = SpotlightSettings(isEnabled: false, excludedFolders: ["Away"])
        // The switch of Spotlight does not take the notes out of Shortcuts, the excluded folders do.
        #expect(titles(await session.intentNotes(matching: "", settings: excluding)) == ["Open"])
        let vault = session.vault.id
        let ids = ["Open.md", "Private/Plain left behind.md", "Journal/2026-12-01.md", "Away/Out.md"]
            .map { IntentNoteID.path(vault: vault, path: $0) }
        #expect(titles(await session.intentNotes(with: ids, settings: excluding)) == ["Open"])
        for id in ids.dropFirst() {
            await #expect(throws: NoteIntentFailure.noteGone) {
                try await session.intentAppend("x", to: id, settings: excluding)
            }
            await #expect(throws: NoteIntentFailure.noteGone) {
                try await session.intentOpenNote(id, settings: excluding)
            }
        }
    }

    /// A mark that is not downloaded says that some folder is protected, not which one.
    @Test func whileTheProtectionIsNotKnownNothingIsOfferedOrWritten() async throws {
        let folder = try TempFolder()
        try folder.write("Open.md", "# Open\n")
        try folder.write(".note62/locked-folders/.0123456789abcdef0123456789abcdef.json.icloud", "x")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await session.intentNotes(matching: "").isEmpty)
        let id = IntentNoteID.path(vault: session.vault.id, path: "Open.md")
        #expect(await session.intentNotes(with: [id]).isEmpty)
        await #expect(throws: NoteIntentFailure.protectionUnclear) { try await session.intentAppend("x", to: id) }
        await #expect(throws: NoteIntentFailure.protectionUnclear) { try await session.intentOpenNote(id) }
        #expect(try session.vault.readNote(at: "Open.md") == "# Open\n")
    }

    @Test func aNoteWithItsOwnIDIsFoundAfterAMoveAndASharedIDIsNotUsed() async throws {
        let folder = try TempFolder()
        try folder.write("One.md", "---\nid: first\n---\n# One\n")
        try folder.write("Copy A.md", "---\nid: same\n---\n# Copy A\n")
        try folder.write("Copy B.md", "---\nid: same\n---\n# Copy B\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let vault = session.vault.id
        let one = try #require(await session.intentNotes(matching: "One").first)
        #expect(one.id == .stable(vault: vault, id: "first"))
        #expect(
            await session.intentNotes(matching: "Copy B").first?.id == .path(vault: vault, path: "Copy B.md"))
        try folder.write("Sub/keep.md")
        try folder.move("One.md", "Sub/Renamed.md")
        await session.reload()
        await session.bringIndexUpToDate()
        #expect(try await session.intentAppend("text", to: one.id) == "Sub/Renamed.md")
        #expect(await session.intentNotes(with: [one.id]).first?.folder == "Sub")
        await #expect(throws: NoteIntentFailure.noteGone) {
            try await session.intentAppend("x", to: .stable(vault: vault, id: "same"))
        }
    }

    @Test func anOpenNoteWithAConflictTakesNothingAndSaysSo() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("Inbox/Tasks.md", "- [ ] a\n")
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 60), autosaveDelay: .seconds(60))
        await session.start()
        defer { session.stop() }
        for path in ["A.md", "Inbox/Tasks.md"] {
            session.open(path)
            #expect(await eventually { session.openNote?.path == path })
            let note = try #require(session.openNote)
            note.editor.applyTextChange(to: "mine\n")
            try folder.write(path, "theirs\n")
            await #expect(throws: NoteIntentFailure.notSaved) {
                if path == "A.md" {
                    try await session.intentAppend("sent", to: .path(vault: session.vault.id, path: path))
                } else {
                    try await session.intentAddTask("sent")
                }
            }
            #expect(note.conflict != nil && !note.editor.text.contains("sent"))
            #expect(try session.vault.readNote(at: path) == "theirs\n")
            note.editor.applyTextChange(to: "theirs\n")
        }
    }

    @Test func aFailedSaveTakesTheTextBack() async throws {
        let folder = try TempFolder()
        try folder.write("Sub/A.md", "# A\n")
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 60), autosaveDelay: .seconds(60))
        await session.start()
        defer { session.stop() }
        session.open("Sub/A.md")
        #expect(await eventually { session.openNote?.path == "Sub/A.md" })
        let note = try #require(session.openNote)
        let before = note.editor.text
        let place = folder.url.appendingPathComponent("Sub").path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: place)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place) }
        await #expect(throws: NoteIntentFailure.notSaved) {
            try await session.intentAppend("sent", to: .path(vault: session.vault.id, path: "Sub/A.md"))
        }
        #expect(note.editor.text == before)
        #expect(try session.vault.readNote(at: "Sub/A.md") == "# A\n")
    }

    @Test func textIsAppendedAsAParagraphAndEmptyTextWritesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\nfirst")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let id = IntentNoteID.path(vault: session.vault.id, path: "A.md")
        #expect(try await session.intentAppend("second\nthird\n\n", to: id) == "A.md")
        #expect(try session.vault.readNote(at: "A.md") == "# A\nfirst\n\nsecond\nthird\n")
        await #expect(throws: NoteIntentFailure.empty) { try await session.intentAppend(" \n", to: id) }
        #expect(session.openNote == nil)
    }

    /// The tree still has the plain note, the disk does not: nothing plain may be made next to the encrypted one.
    @Test func aNoteLockedOrDeletedAMomentAgoIsNotMadeAgain() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 3600))
        await session.start()
        defer { session.stop() }
        try folder.move("A.md", "A.md.n62lock")
        let id = IntentNoteID.path(vault: vault.id, path: "A.md")
        #expect(session.root.item(at: "A.md") != nil)
        #expect(await session.intentNotes(matching: "").isEmpty)
        #expect(await session.intentNotes(with: [id]).isEmpty)
        await #expect(throws: NoteIntentFailure.noteGone) { try await session.intentAppend("x", to: id) }
        #expect(!folder.exists("A.md"))
    }

    @Test func textGoesThroughTheEditorOfTheWindowThatHasTheNote() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let window = try await makeSession(folder)
        defer { window.stop() }
        window.open("A.md")
        #expect(await eventually { window.openNote?.path == "A.md" })
        window.openNote?.editor.applyTextChange(to: "# A\n\ntyped\n")
        let other = try await makeSession(folder)
        defer { other.stop() }
        _ = try await other.intentAppend("sent", to: .path(vault: other.vault.id, path: "A.md"))
        #expect(window.openNote?.editor.text == withID("# A\n\ntyped\n\nsent\n"))
        #expect(try withoutNewID(window.vault.readNote(at: "A.md")) == "# A\n\ntyped\n\nsent\n")
    }

    @Test func aNoteOpensByItsIdentifier() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(try await session.intentOpenNote(.path(vault: session.vault.id, path: "A.md")) == "A.md")
        #expect(await eventually { session.openNotePath == "A.md" })
        // The identifier of another vault never means a note of this one.
        await #expect(throws: NoteIntentFailure.noteGone) {
            try await session.intentOpenNote(.path(vault: UUID(), path: "A.md"))
        }
    }
}
