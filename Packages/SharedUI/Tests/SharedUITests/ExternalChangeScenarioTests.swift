import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// How another program can write a file of the vault. Every one of them must end the same way in the app.
enum OtherProgram: String, CaseIterable, CustomTestStringConvertible, Sendable {
    /// Temporary file, then `rename` over the note (TextEdit, Vim, VS Code).
    case renameOver
    /// The file is removed and created again (`git checkout`).
    case unlinkAndCreate
    /// `FileManager.replaceItemAt` (Finder "Replace", the system's safe save).
    case finderReplace
    /// A plain overwrite in place (`echo > file`).
    case overwriteInPlace

    var testDescription: String { rawValue }

    func write(_ text: String, to path: String, in folder: TempFolder) throws {
        switch self {
        case .renameOver: try folder.replaceByRename(path, text)
        case .unlinkAndCreate: try folder.replaceByUnlinkAndCreate(path, text)
        case .finderReplace: try folder.replaceLikeFinder(path, text)
        case .overwriteInPlace: try folder.write(path, text)
        }
    }
}

/// A file that is changed by another program while the note is open (docs/03, "Změny na disku"; issue 182).
/// Nothing here sleeps for a fixed time: the tests wait for the state they expect, and `settle` gives the point after
/// which "nothing happened" can be asserted.
@MainActor
@Suite struct ExternalChangeScenarioTests {
    // MARK: - Nothing typed: the file is loaded

    @Test(.timeLimit(.minutes(1)), arguments: OtherProgram.allCases, [false, true])
    func aChangeByAnotherProgramIsLoadedWhenNothingIsTyped(_ program: OtherProgram, native: Bool) async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\nbefore\n")
        let session = try await scenarioSession(folder, native: native)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))

        try program.write("# A\nafter, from another program\n", to: "A.md", in: folder)

        #expect(await eventually { buffer.text == "# A\nafter, from another program\n" })
        #expect(note.conflict == nil)
        #expect(!note.isDirty)
        try await session.settle(folder)
        // The app did not write anything back: the file is exactly what the other program wrote.
        #expect(try folder.readText("A.md") == "# A\nafter, from another program\n")
        #expect(session.notePaths() == ["A.md"])
        #expect(note.status == .saved)
    }

    @Test(.timeLimit(.minutes(1)))
    func severalChangesInARowEndWithTheLastOne() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "0\n")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        for step in 1...5 { try folder.replaceByRename("A.md", "\(step)\n") }
        #expect(await eventually { buffer.text == "5\n" })
        try await session.settle(folder)
        #expect(buffer.text == "5\n")
        #expect(try folder.readText("A.md") == "5\n")
        #expect(note.conflict == nil)
    }

    // MARK: - Typed: the other change is a conflict, nothing is overwritten

    @Test(.timeLimit(.minutes(1)), arguments: OtherProgram.allCases, [false, true])
    func aChangeByAnotherProgramWhileTypingIsAConflictAndTheFileIsLeftAlone(
        _ program: OtherProgram, native: Bool
    ) async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\nbefore\n")
        let session = try await scenarioSession(folder, native: native)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type(" and mine", in: note)

        try program.write("# A\ntheirs\n", to: "A.md", in: folder)

        #expect(await eventually { note.conflict != nil })
        try await session.settle(folder)
        // What was typed stays in the editor, the other program's file stays on the disk.
        #expect(buffer.text == "# A\nbefore\n and mine")
        #expect(try folder.readText("A.md") == "# A\ntheirs\n")

        // Neither a save asked for by the user nor the one that closing the window does overwrites it.
        note.saveNow()
        #expect(note.status != .saving, "an unsettled conflict starts no write")
        session.saveOpenNote()
        try await session.settle(folder)
        #expect(try folder.readText("A.md") == "# A\ntheirs\n")
        #expect(note.conflict != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func closingTheSessionWithAnUnsettledConflictKeepsBothVersions() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\nbefore\n")
        let session = try await scenarioSession(folder)
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type(" and mine", in: note)
        try folder.replaceByRename("A.md", "# A\ntheirs\n")
        #expect(await eventually { note.conflict != nil })

        session.stop()

        #expect(try folder.readText("A.md") == "# A\ntheirs\n")
        // What was typed is not lost: it is beside the note.
        let copies = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter {
            $0.hasPrefix("A (local copy")
        }
        #expect(copies.count == 1)
        if let copy = copies.first { #expect(try folder.readText(copy) == "# A\nbefore\n and mine\n") }
    }

    @Test(.timeLimit(.minutes(1)))
    func keepingMineAfterAConflictWritesTheEditorTextAndNothingElse() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\nbefore\n")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type(" and mine", in: note)
        try folder.replaceByRename("A.md", "# A\ntheirs\n")
        #expect(await eventually { note.conflict != nil })

        note.resolveConflict(.keepLocal)
        note.saveNow()

        #expect(await eventually { (try? folder.readText("A.md")) == "# A\nbefore\n and mine\n" })
        #expect(await eventually { note.status == .saved })
        try await session.settle(folder)
        #expect(note.conflict == nil, "our own write does not come back as another conflict")
        #expect(session.notePaths() == ["A.md"])
    }

    @Test(.timeLimit(.minutes(1)))
    func loadingTheirsAfterAConflictLeavesTheFileAsTheyWroteIt() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\nbefore\n")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type(" and mine", in: note)
        try folder.replaceByRename("A.md", Data("# A\r\ntheirs, with CRLF\r\n".utf8))
        #expect(await eventually { note.conflict != nil })

        note.resolveConflict(.useDisk)
        session.saveOpenNote()
        try await session.settle(folder)

        #expect(buffer.text == "# A\r\ntheirs, with CRLF\r\n")
        // Taking their version is not a reason to write the file: the bytes (CRLF) are theirs.
        #expect(try folder.read("A.md") == Data("# A\r\ntheirs, with CRLF\r\n".utf8))
    }

    // MARK: - A change nobody has reported yet

    /// The watcher reports a change after a short delay (FSEvents: 0.1 s). A save that happens in that window does
    /// not know about the change yet: the editor writes with `Vault.writeNote`, which replaces whatever is there.
    /// Here the watcher is made so slow that it never reports in time, which is the window made long.
    @Test(.timeLimit(.minutes(1)))
    func aSaveBeforeTheWatcherReportsDoesNotOverwriteTheOtherProgramsChange() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\nbefore\n")
        let session = try await scenarioSession(folder, pollInterval: 3600)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type(" and mine", in: note)
        try folder.replaceByRename("A.md", "# A\ntheirs, written before the save\n")

        note.saveNow()
        #expect(await eventually { note.status != .saving && note.status != .unsaved })

        let survives =
            try (folder.readText("A.md") == "# A\ntheirs, written before the save\n")
            || FileManager.default.contentsOfDirectory(atPath: folder.url.path).contains {
                (try? folder.readText($0))?.contains("theirs, written before the save") == true && $0 != "A.md"
            }
        // #223: the editor's write is unconditional, so a change
        // made by another program in the short time before the watcher reports it is lost without a trace.
        withKnownIssue("#223: a change that the watcher has not reported yet is overwritten by the save") {
            #expect(survives, "the other program's text must exist somewhere after the save")
        }
    }
}
