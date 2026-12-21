import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// What `git pull`, `checkout`, `rebase` or `stash` do to a vault: hundreds of small files change, appear, vanish or
/// move within a moment (issue 592, part 1B). The tree follows, and the open note is never overwritten or thrown away
/// quietly (docs/03, "Změny na disku").
@MainActor
@Suite struct BulkExternalChangeTests {
    /// Files of the bulk: 120 kept, 80 changed, 60 removed, 60 renamed, 100 added (after the operation).
    private nonisolated static let kept = 120
    private nonisolated static let changed = 80
    private nonisolated static let removed = 60
    private nonisolated static let renamed = 60
    private nonisolated static let added = 100

    private func prepare(_ folder: TempFolder) async throws {
        try folder.write("A.md", "# A\nbefore\n")
        let total = Self.kept + Self.changed + Self.removed + Self.renamed
        try await folder.writeMany(total, path: { "bulk/n\($0).md" }, text: "old\n")
    }

    /// The operation as git does it: rewrites, unlinks, renames and creates, all at once, off the main actor.
    private func runBulk(_ folder: TempFolder, openNoteText: String?) async throws {
        try await OffMain.job {
            let start = Self.kept
            for index in start..<(start + Self.changed) { try folder.write("bulk/n\(index).md", "new\n") }
            let removedStart = start + Self.changed
            for index in removedStart..<(removedStart + Self.removed) { try folder.remove("bulk/n\(index).md") }
            let renamedStart = removedStart + Self.removed
            for index in renamedStart..<(renamedStart + Self.renamed) {
                try folder.move("bulk/n\(index).md", "bulk/renamed-\(index).md")
            }
            for index in 0..<Self.added { try folder.write("added/a\(index).md", "added\n") }
            if let openNoteText { try folder.write("A.md", openNoteText) }
        }.value
    }

    private func expectTreeMatchesDisk(_ session: VaultSession) async {
        let expected =
            (0..<(Self.kept + Self.changed)).map { "bulk/n\($0).md" }
            + (0..<Self.renamed).map { "bulk/renamed-\($0 + Self.kept + Self.changed + Self.removed).md" }
            + (0..<Self.added).map { "added/a\($0).md" } + ["A.md"]
        #expect(await eventually { session.notePaths() == expected.sorted() }, "the tree follows the bulk change")
    }

    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func aBulkChangeWithTheOpenNoteUntouchedLeavesTheEditorAlone(native: Bool) async throws {
        let folder = try TempFolder()
        try await prepare(folder)
        let session = try await scenarioSession(folder, native: native)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type(" and mine", in: note)

        try await runBulk(folder, openNoteText: nil)

        await expectTreeMatchesDisk(session)
        try await session.settle(folder)
        // The note was not part of it: the typed text is in the editor and nothing was reported against it.
        #expect(buffer.text == withID("# A\nbefore\n and mine"))
        #expect(note.conflict == nil)
        #expect(try folder.readText("A.md") == "# A\nbefore\n")
    }

    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func aBulkChangeOfTheOpenNoteWhileTypingIsAConflictAndNothingIsLost(native: Bool) async throws {
        let folder = try TempFolder()
        try await prepare(folder)
        let session = try await scenarioSession(folder, native: native)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type(" and mine", in: note)

        try await runBulk(folder, openNoteText: "# A\nfrom the checkout\n")

        #expect(await eventually { note.conflict != nil })
        await expectTreeMatchesDisk(session)
        try await session.settle(folder)
        // What was typed stays in the editor, what git wrote stays on the disk; saving does not decide between them.
        #expect(buffer.text == withID("# A\nbefore\n and mine"))
        note.saveNow()
        session.saveOpenNote()
        try await session.settle(folder)
        #expect(try folder.readText("A.md") == "# A\nfrom the checkout\n")
        #expect(note.conflict != nil)
    }

    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func aBulkChangeOfTheOpenNoteWithNothingTypedIsLoaded(native: Bool) async throws {
        let folder = try TempFolder()
        try await prepare(folder)
        let session = try await scenarioSession(folder, native: native)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))

        try await runBulk(folder, openNoteText: "# A\nfrom the checkout\n")

        #expect(await eventually { buffer.text == withID("# A\nfrom the checkout\n") })
        await expectTreeMatchesDisk(session)
        try await session.settle(folder)
        #expect(note.conflict == nil)
        #expect(!note.isDirty)
        #expect(try folder.readText("A.md") == "# A\nfrom the checkout\n")
    }

    @Test(.timeLimit(.minutes(2)))
    func aBulkChangeThatRemovesTheOpenNoteWhileTypingKeepsTheTypedText() async throws {
        let folder = try TempFolder()
        try await prepare(folder)
        let session = try await scenarioSession(folder)
        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        buffer.type(" and mine", in: note)

        try await runBulk(folder, openNoteText: nil)
        try folder.remove("A.md")
        #expect(await eventually { session.root.item(at: "A.md") == nil })

        // The editor still holds the text, and closing the session writes it back instead of dropping it.
        #expect(buffer.text == withID("# A\nbefore\n and mine"))
        session.stop()
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.hasSuffix(".md") }
        let holders = try names.filter { try folder.readText($0).contains("and mine") }
        #expect(holders.count == 1, "the typed text was kept in \(holders)")
    }
}
