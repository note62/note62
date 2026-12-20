import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct NewItemModelTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60),
            workspaceStore: nil, dayNotifications: NotificationCenter())
        await session.start()
        return session
    }

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("Work/C.md", "# C\n")
        try folder.write("Work/Flow.mermaid", "graph TD\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        return folder
    }

    @Test func theNameStartsAsUntitledAndIsUsable() async throws {
        let session = try await session(try vaultFolder())
        defer { session.stop() }
        let model = session.newItemModel(.note)
        #expect(model.name == String(localized: "Untitled"))
        #expect(model.error == nil)
        #expect(model.canCreate)
    }

    @Test func anEmptyNameIsRefusedWithoutAMessage() async throws {
        let session = try await session(try vaultFolder())
        defer { session.stop() }
        let model = session.newItemModel(.note)
        model.name = "   "
        #expect(model.error == .empty)
        #expect(model.message == nil)
        #expect(!model.canCreate)
    }

    @Test func aNameOfOnlyForbiddenCharactersIsInvalid() async throws {
        let session = try await session(try vaultFolder())
        defer { session.stop() }
        let model = session.newItemModel(.note)
        model.name = "/:*?"
        #expect(model.error == .invalid)
        #expect(model.message != nil)
        model.name = "..."
        #expect(model.error == .invalid)
        #expect(!model.canCreate)
    }

    @Test func aNoteModelMadeForAFolderTargetsThatFolder() async throws {
        let session = try await session(try vaultFolder())
        defer { session.stop() }
        #expect(session.newItemModel(.note, in: "Work").folder == "Work")
    }

    @Test func aTakenNameInTheSameFolderIsRefused() async throws {
        let session = try await session(try vaultFolder())
        defer { session.stop() }
        let model = session.newItemModel(.note, in: "")
        model.name = "A"
        #expect(model.error == .exists)
        model.name = "a.md"
        #expect(model.error == .exists)
        model.name = "Secret"
        #expect(model.error == .exists)
        #expect(!model.canCreate)
        // The same name in another folder is free.
        let other = session.newItemModel(.note, in: "Work")
        other.name = "A"
        #expect(other.error == nil)
    }

    @Test func aDiagramChecksItsOwnExtension() async throws {
        let session = try await session(try vaultFolder())
        defer { session.stop() }
        let taken = session.newItemModel(.diagram(.mermaid), in: "Work")
        taken.name = "Flow"
        #expect(taken.error == .exists)
        let free = session.newItemModel(.diagram(.plantuml), in: "Work")
        free.name = "Flow"
        #expect(free.error == nil)
        // A note of that name does not block a diagram.
        let sameAsNote = session.newItemModel(.diagram(.mermaid), in: "")
        sameAsNote.name = "A"
        #expect(sameAsNote.error == nil)
    }

    @Test func theFolderIsTheNewNoteFolder() async throws {
        let session = try await session(try vaultFolder())
        defer { session.stop() }
        #expect(session.newItemModel(.note).folder == "")
        session.selection = "Work"
        #expect(session.newItemModel(.note).folder == "Work")
        session.selection = "Work/C.md"
        #expect(session.newItemModel(.note).folder == "Work")
    }

    @Test func createWritesTheFileUnderTheTypedNameAndOpensIt() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let model = session.newItemModel(.note, in: "Work")
        model.name = "Plan.md"
        let path = await model.create()
        #expect(path == "Work/Plan.md")
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Work/Plan.md").path))
        #expect(session.openNotePath == "Work/Plan.md")
    }

    @Test func createDoesNothingForAnUnusableName() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let model = session.newItemModel(.note)
        model.name = "A"
        #expect(await model.create() == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("A 2.md").path))
    }

    @Test func aDiagramIsCreatedWithItsExtension() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let model = session.newItemModel(.diagram(.plantuml))
        model.name = "Sequence"
        #expect(await model.create() == "Sequence.puml")
    }
}
