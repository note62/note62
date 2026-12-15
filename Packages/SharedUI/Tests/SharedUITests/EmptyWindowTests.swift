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

/// A window without a tab is empty: the app never makes a note nor opens another one by itself (docs/09).
@MainActor
@Suite struct EmptyWindowTests {
    private func noteCount(_ folder: TempFolder) -> Int {
        // Without the trash (a hidden folder of the vault).
        let names = (try? FileManager.default.subpathsOfDirectory(atPath: folder.url.path)) ?? []
        return names.filter { $0.hasSuffix(".md") && !$0.hasPrefix(".") }.count
    }

    @Test func closingTheLastTabLeavesNoTab() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        session.closeActiveTab()
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.tabs.isEmpty)
        #expect(session.activeTabID == nil)
        #expect(session.openNote == nil)
        #expect(noteCount(folder) == 3)
    }

    @Test func closingAnotherTabOpensNothingNew() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("C.md", inNewTab: true)
        session.closeTab(session.tabs[0].id)
        #expect(session.tabs.map(\.path) == ["C.md"])
    }

    @Test func deletingTheOpenNoteFromOutsideClosesItsTab() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("A.md"))
        #expect(await eventually { session.tabs.isEmpty })
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.tabs.isEmpty)
        #expect(session.openNote == nil)
        #expect(noteCount(folder) == 2)
    }

    /// An in-app rename or move: the watcher may see the old path vanish before the tabs are remapped, and the
    /// tab must stay for the remap to follow the note.
    @Test func aNoteVanishingBecauseOfARefactorKeepsItsTab() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        session.pathsInRefactor = ["A.md"]
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("A.md"))
        #expect(await eventually { session.root.item(at: "A.md") == nil })
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.tabs.map(\.path) == ["A.md"])
        // Once the refactor is over, the same disappearance closes the tab again.
        session.pathsInRefactor = []
        session.closeTabsOfVanishedNote("A.md")
        #expect(session.tabs.isEmpty)
    }

    @Test func deletingTheOpenNoteFromOutsideKeepsTheOtherTabs() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("C.md", inNewTab: true)
        #expect(await eventually { session.openNote?.path == "C.md" })
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("C.md"))
        #expect(await eventually { session.tabs.map(\.path) == ["A.md"] })
        #expect(await eventually { session.openNote?.path == "A.md" })
    }

    @Test func deletingTheNoteOfTheLastTabInTheAppLeavesNoTab() async throws {
        let folder = try notesByAge()
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        _ = try await session.moveToTrash("A.md")
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.tabs.isEmpty)
        #expect(noteCount(folder) == 2)
    }

    @Test func deletingTheOnlyNoteOfTheVaultCreatesNoNote() async throws {
        let folder = try TempFolder()
        try folder.write("Only.md", "# Only\n")
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.open("Only.md")
        #expect(await eventually { session.openNote?.path == "Only.md" })
        _ = try await session.moveToTrash("Only.md")
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.tabs.isEmpty)
        #expect(noteCount(folder) == 0)
        #expect(session.root.children.filter { $0.kind == .note }.isEmpty)
    }

    @Test func anEmptyVaultOpensWithoutTabAndNote() async throws {
        let folder = try TempFolder()
        let session = try await windowSession(folder)
        defer { session.stop() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.tabs.isEmpty)
        #expect(noteCount(folder) == 0)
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

    @Test func aWorkspaceOfOnlyEmptyTabsOpensNothing() async throws {
        let folder = try notesByAge()
        let store = MemoryWorkspaceStore()
        let vault = try Vault.open(at: folder.url)
        store.save(SavedWorkspace(tabs: [NoteTab()], activeTab: nil, expanded: []), vault: vault.id)
        let session = try await windowSession(folder, store: store)
        defer { session.stop() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.tabs.isEmpty)
        #expect(noteCount(folder) == 3)
    }

    @Test func thePhoneOpensNothingWhenTheOpenNoteIsDeleted() async throws {
        let folder = try TempFolder()
        try folder.write("Only.md", "# Only\n")
        let session = try await windowSession(folder)
        defer { session.stop() }
        session.managesTabs = false
        session.open("Only.md")
        #expect(await eventually { session.openNote?.path == "Only.md" })
        _ = try await session.moveToTrash("Only.md")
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
