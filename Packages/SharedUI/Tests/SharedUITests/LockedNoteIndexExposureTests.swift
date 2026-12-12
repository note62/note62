import Foundation
import IndexKit
import Testing
import VaultKit

@testable import SharedUI

/// Where the text of a locked note could be left in the app's own data and in the vault folder, the place the system's
/// search (Spotlight) reads from: nowhere (docs/16). The app itself puts nothing into Core Spotlight (docs/10 plans it).
@MainActor
@Suite struct LockedNoteIndexExposureTests {
    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func theIndexHoldsNothingOfALockedNote(unlocked: Bool) async throws {
        let vault = try await ExposedVault(unlocked: unlocked)
        defer { vault.stop() }
        let index = vault.index

        #expect(try await index.search(Canary.stem).isEmpty)
        for word in Canary.all { #expect(try await index.search(word).isEmpty, "\(word)") }
        let notes = try await index.notes()
        #expect(notes.map(\.path) == ["Public.md"], "only the plain note is a note of the index")
        #expect(Canary.leaks(in: notes.compactMap(\.frontmatterJSON).joined()).isEmpty)
        #expect(Canary.leaks(in: notes.map(\.title).joined(separator: " ")).isEmpty)
        let tags = try await index.tags().map(\.name).joined(separator: " ")
        #expect(Canary.leaks(in: tags).isEmpty)
        let tasks = try await index.allTasks().map(\.task.source).joined(separator: "\n")
        #expect(Canary.leaks(in: tasks).isEmpty)
        #expect(tasks.contains("public today"), "the tasks of plain notes are there")
        var headings: [String] = []
        for note in notes { headings += try await index.headings(ofNote: note.id).map(\.text) }
        #expect(Canary.leaks(in: headings.joined(separator: " ")).isEmpty)
        let publicNote = try #require(notes.first)
        // Public.md links to the locked note by name; the locked note's own link to Public.md is not known.
        #expect(try await index.backlinks(to: publicNote.id).isEmpty)
        let issues = try await index.issues().map(\.message).joined(separator: " ")
        #expect(Canary.leaks(in: issues).isEmpty)
        let attachments = try await index.attachments().map(\.path).joined(separator: " ")
        #expect(Canary.leaks(in: attachments).isEmpty)
    }

    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    func noFileOfTheIndexOrOfTheVaultHoldsTheTextOfALockedNote(unlocked: Bool) async throws {
        let vault = try await ExposedVault(unlocked: unlocked)
        defer { vault.stop() }
        // Every word, in every file the app and the system could read: the database with its log, and the folder.
        for word in Canary.all + [Canary.stem] {
            #expect(filesContaining(word, below: vault.indexFolder).isEmpty, "index: \(word)")
            #expect(filesContaining(word, below: vault.folder.url).isEmpty, "vault: \(word)")
        }
        // The folder holds the locked file (names are not secret), the plain notes and the vault's own settings, and no
        // leftover of the locking (a temporary copy).
        let names = try FileManager.default.subpathsOfDirectory(atPath: vault.folder.url.path)
        #expect(names.contains("Secret.md.n62lock") && !names.contains("Secret.md"))
        #expect(!names.contains { $0.contains(".n62tmp-") }, "no temporary file is left: \(names)")
        // Also not in the text the quick open and the tree show: only the name.
        let candidates = await vault.session.quickOpenCandidates()
        #expect(candidates.contains { $0.path == "Secret.md.n62lock" })
        #expect(Canary.leaks(in: candidates.map { "\($0.path) \($0.title)" }.joined(separator: " ")).isEmpty)
    }
}
