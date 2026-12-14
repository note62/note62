import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
private func windowSession(_ folder: TempFolder, store: (any WorkspaceStore)? = nil) async throws -> VaultSession {
    let session = VaultSession(
        vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
        autosaveDelay: .milliseconds(60), workspaceStore: store)
    await session.start()
    return session
}

private func touch(_ folder: TempFolder, _ path: String, ageInSeconds: TimeInterval) throws {
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSinceNow: -ageInSeconds)],
        ofItemAtPath: folder.url.appendingPathComponent(path).path)
}

@MainActor
private func notesByAge() throws -> TempFolder {
    let folder = try TempFolder()
    try folder.write("A.md", "# A\n")
    try folder.write("Sub/B.md", "# B\n")
    try folder.write("C.md", "# C\n")
    try touch(folder, "A.md", ageInSeconds: 300)
    try touch(folder, "Sub/B.md", ageInSeconds: 10)
    try touch(folder, "C.md", ageInSeconds: 600)
    return folder
}

/// A window never shows a tab without content, nor an empty state: what takes the place of the last tab is
/// decided in one place (`VaultSession.emptyWindowTarget()`, docs/09).
@MainActor
@Suite struct EmptyWindowTests {
    @Test func theTargetIsTheNoteChangedLast() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        #expect(await session.emptyWindowTarget() == .note("Sub/B.md"))
    }

    @Test func aLockedNoteIsNotTheTarget() async throws {
        let folder = try notesByAge()
        try folder.write("Newest.md.n62lock", "locked")
        let session = try await windowSession(folder)
        defer { session.stop() }
        #expect(await session.emptyWindowTarget() == .note("Sub/B.md"))
    }

    @Test func anEmptyVaultGetsANewNote() async throws {
        let folder = try TempFolder()
        let session = try await windowSession(folder)
        defer { session.stop() }
        #expect(await session.emptyWindowTarget() == .newNote)
    }

    @Test func closingTheLastTabOpensTheNoteChangedLast() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        session.closeActiveTab()
        #expect(session.tabs.isEmpty)
        await session.emptyWindowTask?.value
        #expect(session.tabs.map(\.path) == ["Sub/B.md"])
        #expect(session.activeTab?.path == "Sub/B.md")
        #expect(await eventually { session.openNote?.path == "Sub/B.md" })
    }

    @Test func closingAnotherTabOpensNothingNew() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("C.md", inNewTab: true)
        session.closeTab(session.tabs[0].id)
        #expect(session.emptyWindowTask == nil)
        #expect(session.tabs.map(\.path) == ["C.md"])
    }

    @Test func deletingTheNoteOfTheLastTabOpensTheNoteChangedLast() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        _ = try await session.moveToTrash("A.md")
        await session.emptyWindowTask?.value
        #expect(session.tabs.map(\.path) == ["Sub/B.md"])
    }

    @Test func closingTheLastTabOfAnEmptyVaultCreatesANewNote() async throws {
        let folder = try TempFolder()
        try folder.write("Only.md", "# Only\n")
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("Only.md")
        #expect(await eventually { session.openNote?.path == "Only.md" })
        _ = try await session.moveToTrash("Only.md")
        await session.emptyWindowTask?.value
        #expect(session.tabs.count == 1)
        #expect(session.tabs.first?.path != nil)
        #expect(session.tabs.first?.path != "Only.md")
    }

    @Test func aTabWithoutContentIsNotRestored() async throws {
        let folder = try notesByAge()
        let store = MemoryWorkspaceStore()
        let vault = try Vault.open(at: folder.url)
        var history = NavigationHistory()
        history.visit("C.md")
        let tabs = [NoteTab(), NoteTab(history: history)]
        store.save(SavedWorkspace(tabs: tabs, activeTab: tabs[0].id, expanded: []), vault: vault.id)
        let session = try await windowSession(folder, store: store)
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["C.md"])
    }

    @Test func aWorkspaceOfOnlyEmptyTabsOpensTheFallback() async throws {
        let folder = try notesByAge()
        let store = MemoryWorkspaceStore()
        let vault = try Vault.open(at: folder.url)
        store.save(SavedWorkspace(tabs: [NoteTab()], activeTab: nil, expanded: []), vault: vault.id)
        let session = try await windowSession(folder, store: store)
        defer { session.stop() }
        await session.emptyWindowTask?.value
        #expect(session.tabs.map(\.path) == ["Sub/B.md"])
    }

    @Test func thePhoneOpensNothingWhenTheOpenNoteIsDeleted() async throws {
        let folder = try TempFolder()
        try folder.write("Only.md", "# Only\n")
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.fillsEmptyWindow = false
        session.open("Only.md")
        #expect(await eventually { session.openNote?.path == "Only.md" })
        _ = try await session.moveToTrash("Only.md")
        #expect(session.emptyWindowTask == nil)
        #expect(session.tabs.isEmpty)
        #expect(session.root.children.filter { $0.kind == .note }.isEmpty)
    }

    @Test func aNoteCreatedWithoutOpeningLeavesTheTabsAlone() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("A.md")
        let path = try #require(await session.createNote(named: "Fresh", opening: false))
        #expect(session.root.item(at: path) != nil)
        #expect(session.tabs.map(\.path) == ["A.md"])
    }
}
