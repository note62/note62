import Foundation
import Testing
import VaultKit

@testable import EditorKit
@testable import SharedUI

@MainActor
final class MemoryWorkspaceStore: WorkspaceStore {
    var saved: [UUID: SavedWorkspace] = [:]
    func load(vault: UUID) -> SavedWorkspace? { saved[vault] }
    func save(_ workspace: SavedWorkspace, vault: UUID) { saved[vault] = workspace }
}

@MainActor
private func tabSession(
    _ folder: TempFolder, store: (any WorkspaceStore)? = nil
) async throws -> VaultSession {
    let vault = try Vault.open(at: folder.url)
    let session = VaultSession(
        vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60),
        workspaceStore: store)
    await session.start()
    return session
}

@MainActor
private func notesFolder() throws -> TempFolder {
    let folder = try TempFolder()
    try folder.write("A.md", "# A\n\nline 2\nline 3\n")
    try folder.write("B.md", "# B\n")
    try folder.write("C.md", "# C\n")
    try folder.write("Sub/D.md", "# D\n")
    return folder
}

@MainActor
private func waitFor(_ session: VaultSession, _ path: String) async -> Bool {
    await eventually { session.openNote?.path == path }
}

@MainActor
@Suite struct NavigationHistoryTests {
    @Test func visitingAddsEntriesAndGoesBackAndForward() {
        var history = NavigationHistory()
        history.visit("A.md")
        history.visit("B.md")
        history.visit("C.md")
        #expect(history.current?.path == "C.md")
        #expect(history.back()?.path == "B.md")
        #expect(history.back()?.path == "A.md")
        #expect(history.back() == nil)
        #expect(!history.canGoBack)
        #expect(history.forward()?.path == "B.md")
        #expect(history.canGoForward)
    }

    @Test func visitingAfterGoingBackDropsTheForwardEntries() {
        var history = NavigationHistory()
        history.visit("A.md")
        history.visit("B.md")
        history.back()
        history.visit("C.md")
        #expect(history.entries.map(\.path) == ["A.md", "C.md"])
        #expect(!history.canGoForward)
    }

    @Test func visitingTheCurrentNoteKeepsOneEntry() {
        var history = NavigationHistory()
        history.visit("A.md")
        history.visit("A.md")
        #expect(history.entries.count == 1)
        history.visit("A.md", line: 7)
        #expect(history.current?.line == 7)
    }

    @Test func thePositionIsKeptPerEntry() {
        var history = NavigationHistory()
        history.visit("A.md")
        history.updateCurrentLine(12)
        history.visit("B.md")
        #expect(history.back()?.line == 12)
    }

    @Test func missingNotesAreSkipped() {
        var history = NavigationHistory()
        for path in ["A.md", "B.md", "C.md"] { history.visit(path) }
        #expect(history.back(exists: { $0 != "B.md" })?.path == "A.md")
        #expect(history.canGoForward(exists: { $0 != "B.md" }))
        #expect(!history.canGoBack(exists: { _ in false }))
    }

    @Test func theHistoryIsLimited() {
        var history = NavigationHistory()
        for number in 0..<(NavigationHistory.limit + 20) { history.visit("N\(number).md") }
        #expect(history.entries.count == NavigationHistory.limit)
        #expect(history.current?.path == "N\(NavigationHistory.limit + 19).md")
    }

    @Test func pruningKeepsTheNearestSurvivor() {
        var history = NavigationHistory()
        for path in ["A.md", "B.md", "C.md"] { history.visit(path) }
        history.prune { $0 != "C.md" }
        #expect(history.entries.map(\.path) == ["A.md", "B.md"])
        #expect(history.current?.path == "B.md")
        history.prune { _ in false }
        #expect(history.current == nil)
    }
}

@MainActor
@Suite struct TabsTests {
    @Test func theFirstNoteOpensATab() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        #expect(session.tabs.isEmpty)
        session.select("A.md")
        #expect(session.tabs.count == 1)
        #expect(session.activeTab?.path == "A.md")
        #expect(await waitFor(session, "A.md"))
    }

    @Test func selectingReplacesTheNoteOfTheActiveTab() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.select("A.md")
        session.select("B.md")
        #expect(session.tabs.count == 1)
        #expect(session.activeTab?.path == "B.md")
        #expect(session.activeTab?.history.entries.map(\.path) == ["A.md", "B.md"])
    }

    @Test func openingInANewTabKeepsTheOtherTab() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        #expect(session.tabs.map(\.path) == ["A.md", "B.md"])
        #expect(session.activeTab?.path == "B.md")
        #expect(await waitFor(session, "B.md"))
    }

    @Test func aNoteOfAnotherTabIsActivatedInsteadOfOpenedTwice() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        session.open("A.md", inNewTab: true)
        #expect(session.tabs.count == 2)
        #expect(session.activeTab?.path == "A.md")
        #expect(await waitFor(session, "A.md"))
    }

    @Test func selectingANoteOfAnotherTabActivatesThatTab() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        session.select("A.md")
        #expect(session.tabs.map(\.path) == ["A.md", "B.md"])
        #expect(session.activeTab?.path == "A.md")
        #expect(await waitFor(session, "A.md"))
        #expect(session.tabs[1].history.entries.count == 1)
    }

    @Test func openingANoteOfAnotherTabInTheSameTabActivatesThatTabAtTheLine() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        session.open("A.md", line: 2)
        #expect(session.tabs.count == 2)
        #expect(session.activeTab?.path == "A.md")
        #expect(session.activeTab?.history.current?.line == 2)
        #expect(await waitFor(session, "A.md"))
    }

    @Test func openingTheNoteOfTheActiveTabAgainOnlyMovesToTheLine() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await waitFor(session, "A.md"))
        session.open("A.md", line: 3, inNewTab: true)
        #expect(session.tabs.count == 1)
        #expect(session.activeTab?.history.current?.line == 3)
    }

    @Test func aTaskViewOpensInATabOfItsOwn() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await waitFor(session, "A.md"))
        session.showTaskView(.today)
        #expect(session.tabs.count == 2)
        #expect(session.tabs[0].path == "A.md")
        #expect(session.activeTab?.view == .tasks(.today))
        #expect(session.taskView?.kind == .today)
        #expect(session.openNote == nil)
    }

    @Test func anEmptyTabTakesTheView() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.newTab()
        session.showTaskView(.overdue)
        #expect(session.tabs.count == 1)
        #expect(session.activeTab?.view == .tasks(.overdue))
    }

    @Test func aViewThatATabShowsIsActivatedNotOpenedTwice() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.showTaskView(.today)
        session.open("B.md", inNewTab: true)
        session.showTaskView(.today)
        #expect(session.tabs.count == 3)
        #expect(session.activeTab?.view == .tasks(.today))
        session.showTaskView(.upcoming)
        #expect(session.tabs.count == 4)
        session.showTaskView(.today)
        #expect(session.tabs.count == 4)
        #expect(session.taskView?.kind == .today)
    }

    @Test func aNewViewHasATabAndClosingItClosesTheTab() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await waitFor(session, "A.md"))
        session.showTaskView(.today)
        session.closeView()
        #expect(session.tabs.map(\.path) == ["A.md"])
        #expect(session.taskView == nil)
        #expect(await waitFor(session, "A.md"))
    }

    @Test func backAndForwardWorkInAViewTab() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.showTaskView(.today)
        session.select("A.md")
        #expect(session.activeTab?.path == "A.md")
        session.goBack()
        #expect(session.activeTab?.view == .tasks(.today))
        #expect(session.taskView != nil)
        session.goForward()
        #expect(session.activeTab?.path == "A.md")
        #expect(session.taskView == nil)
    }

    @Test func movingANoteOntoAnotherTabMergesTheTabs() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        session.remapPaths([(from: "A.md", to: "B.md")])
        #expect(session.tabs.map(\.path) == ["B.md"])
        #expect(session.activeTab?.path == "B.md")
    }

    @Test func mergingKeepsTheActiveTab() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        session.remapPaths([(from: "B.md", to: "A.md")])
        #expect(session.tabs.count == 1)
        #expect(session.tabs.first?.id == session.activeTabID)
    }

    @Test func newTabIsEmptyAndTheNextNoteFillsIt() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.select("A.md")
        session.newTab()
        #expect(session.tabs.count == 2)
        #expect(session.activeTab?.path == nil)
        #expect(session.openNote == nil)
        #expect(session.note == .none)
        session.select("B.md")
        #expect(session.tabs.map(\.path) == ["A.md", "B.md"])
        #expect(session.tabs[0].history.entries.count == 1)
    }

    @Test func anEmptyTabDoesNotShowTheAttachmentOfTheTabBefore() async throws {
        let folder = try notesFolder()
        try folder.write("photo.png", "png")
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.select("A.md")
        session.select("photo.png")
        #expect(session.openAttachmentPath == "photo.png")
        session.newTab()
        #expect(session.openAttachmentPath == nil)
        #expect(session.note == .none)
    }

    @Test func switchingTabsShowsTheirNotes() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        let first = session.tabs[0].id
        session.activateTab(first)
        #expect(await waitFor(session, "A.md"))
        #expect(session.selection == "A.md")
        session.nextTab()
        #expect(await waitFor(session, "B.md"))
        session.nextTab()
        #expect(await waitFor(session, "A.md"))
        session.previousTab()
        #expect(await waitFor(session, "B.md"))
    }

    @Test func switchingTabsWritesTheUnsavedChanges() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await waitFor(session, "A.md"))
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("more", in: note)
        session.open("B.md", inNewTab: true)
        #expect(try String(contentsOf: folder.url.appendingPathComponent("A.md"), encoding: .utf8).contains("more"))
        withExtendedLifetime(buffer) {}
    }

    @Test func closingATabWritesTheUnsavedChangesAndActivatesANeighbour() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        session.open("C.md", inNewTab: true)
        #expect(await waitFor(session, "C.md"))
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("typed", in: note)
        session.closeActiveTab()
        #expect(try String(contentsOf: folder.url.appendingPathComponent("C.md"), encoding: .utf8).contains("typed"))
        withExtendedLifetime(buffer) {}
        #expect(session.tabs.map(\.path) == ["A.md", "B.md"])
        #expect(session.activeTab?.path == "B.md")
        #expect(await waitFor(session, "B.md"))
    }

    @Test func closingTheLastTabLeavesNoNote() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await waitFor(session, "A.md"))
        session.closeActiveTab()
        #expect(session.tabs.isEmpty)
        #expect(session.activeTabID == nil)
        #expect(session.openNote == nil)
        session.open("B.md")
        #expect(session.tabs.count == 1)
        #expect(await waitFor(session, "B.md"))
    }

    @Test func closingAnotherTabKeepsTheActiveNote() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        #expect(await waitFor(session, "B.md"))
        let note = session.openNote
        session.closeTab(session.tabs[0].id)
        #expect(session.tabs.map(\.path) == ["B.md"])
        #expect(session.openNote === note)
    }

    @Test func closeOthersKeepsOneTab() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        session.open("C.md", inNewTab: true)
        session.closeOtherTabs(keeping: session.tabs[1].id)
        #expect(session.tabs.map(\.path) == ["B.md"])
        #expect(await waitFor(session, "B.md"))
    }

    @Test func backAndForwardStayInTheirTab() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md")
        session.open("C.md", inNewTab: true)
        #expect(!session.canGoBack)
        session.activateTab(session.tabs[0].id)
        #expect(session.canGoBack)
        session.goBack()
        #expect(session.activeTab?.path == "A.md")
        #expect(await waitFor(session, "A.md"))
        #expect(session.canGoForward)
        session.goForward()
        #expect(session.activeTab?.path == "B.md")
        #expect(await waitFor(session, "B.md"))
        #expect(session.tabs.count == 2)
    }

    @Test func goingBackRestoresThePositionInTheNote() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await waitFor(session, "A.md"))
        let note = try #require(session.openNote)
        note.editor.selection = NSRange(location: 8, length: 0)
        #expect(note.caretLine == 2)
        session.open("B.md")
        #expect(session.tabs[0].history.entries[0].line == 2)
        session.goBack()
        #expect(session.pendingReveal?.path == "A.md")
        #expect(session.pendingReveal?.line == 2)
        #expect(await waitFor(session, "A.md"))
    }

    @Test func goingBackSkipsDeletedNotes() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md")
        session.open("C.md")
        try folder.remove("B.md")
        await session.reload()
        session.goBack()
        #expect(session.activeTab?.path == "A.md")
    }

    @Test func goingBackWithoutHistoryDoesNothing() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.goBack()
        session.open("A.md")
        session.goBack()
        session.goForward()
        #expect(session.activeTab?.path == "A.md")
    }
}

@MainActor
@Suite struct WorkspaceRestoreTests {
    @Test func tabsAndExpandedFoldersComeBack() async throws {
        let folder = try notesFolder()
        let store = MemoryWorkspaceStore()
        let first = try await tabSession(folder, store: store)
        first.open("A.md")
        first.open("Sub/D.md", inNewTab: true)
        first.open("B.md", inNewTab: true)
        first.activateTab(first.tabs[1].id)
        first.stop()

        let second = try await tabSession(folder, store: store)
        defer { second.stop() }
        #expect(second.tabs.map(\.path) == ["A.md", "Sub/D.md", "B.md"])
        #expect(second.activeTab?.path == "Sub/D.md")
        #expect(second.isExpanded("Sub"))
        #expect(await waitFor(second, "Sub/D.md"))
    }

    @Test func historyAndPositionSurviveARestart() async throws {
        let folder = try notesFolder()
        let store = MemoryWorkspaceStore()
        let first = try await tabSession(folder, store: store)
        first.open("A.md")
        first.open("B.md")
        first.stop()

        let second = try await tabSession(folder, store: store)
        defer { second.stop() }
        #expect(second.activeTab?.history.entries.map(\.path) == ["A.md", "B.md"])
        #expect(second.canGoBack)
    }

    @Test func duplicateTabsAreMergedWhenRestored() async throws {
        let folder = try notesFolder()
        let store = MemoryWorkspaceStore()
        var one = NavigationHistory()
        one.visit("A.md")
        var two = NavigationHistory()
        two.visit("B.md")
        var three = NavigationHistory()
        three.visit("A.md")
        let tabs = [NoteTab(history: one), NoteTab(history: two), NoteTab(history: three)]
        let vaultID = try Vault.open(at: folder.url).id
        store.save(SavedWorkspace(tabs: tabs, activeTab: tabs[2].id, expanded: []), vault: vaultID)

        let session = try await tabSession(folder, store: store)
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["B.md", "A.md"])
        #expect(session.activeTab?.id == tabs[2].id)
        #expect(await waitFor(session, "A.md"))
    }

    @Test func viewTabsComeBackAfterARestart() async throws {
        let folder = try notesFolder()
        let store = MemoryWorkspaceStore()
        let first = try await tabSession(folder, store: store)
        first.open("A.md")
        first.showTaskView(.tag("garden"))
        first.stop()

        let second = try await tabSession(folder, store: store)
        defer { second.stop() }
        #expect(second.tabs.map(\.view) == [nil, .tasks(.tag("garden"))])
        #expect(second.activeTab?.view == .tasks(.tag("garden")))
        #expect(second.taskView?.kind == .tag("garden"))
    }

    @Test func missingNotesAndFoldersAreDropped() async throws {
        let folder = try notesFolder()
        let store = MemoryWorkspaceStore()
        let first = try await tabSession(folder, store: store)
        first.open("A.md")
        first.open("Sub/D.md", inNewTab: true)
        first.stop()
        try folder.remove("Sub")

        let second = try await tabSession(folder, store: store)
        defer { second.stop() }
        #expect(second.tabs.map(\.path) == ["A.md"])
        #expect(!second.isExpanded("Sub"))
        #expect(second.expanded.isEmpty)
    }

    @Test func nothingIsStoredBeforeTheRestore() async throws {
        let folder = try notesFolder()
        let store = MemoryWorkspaceStore()
        let vault = try Vault.open(at: folder.url)
        store.saved[vault.id] = SavedWorkspace(tabs: [NoteTab(history: history("B.md"))])
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), workspaceStore: store)
        session.setExpanded("Sub", true)
        #expect(store.saved[vault.id]?.tabs.map(\.path) == ["B.md"])
    }

    @Test func withoutAStoreEverythingStillWorks() async throws {
        let folder = try notesFolder()
        let session = try await tabSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(session.tabs.count == 1)
    }

    private func history(_ path: String) -> NavigationHistory {
        var history = NavigationHistory()
        history.visit(path)
        return history
    }
}

@Suite struct WorkspaceStoreTests {
    @MainActor @Test func userDefaultsStoreRoundTrips() throws {
        let suite = "note62-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsWorkspaceStore(defaults: defaults)
        let vault = UUID()
        #expect(store.load(vault: vault) == nil)
        var history = NavigationHistory()
        history.visit("A.md", line: 3)
        let workspace = SavedWorkspace(tabs: [NoteTab(history: history)], activeTab: nil, expanded: ["Sub"])
        store.save(workspace, vault: vault)
        #expect(store.load(vault: vault) == workspace)
        #expect(store.load(vault: UUID()) == nil)
    }
}
