import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct VaultSessionTests {
    private func sampleFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Inbox.md", "# Inbox\n")
        try folder.write("Projects/Garden/Plan.md", "# Plan\n")
        try folder.write("Projects/Overview.md", "# Overview\n")
        try folder.write("Empty/placeholder.png", "x")
        return folder
    }

    @Test func aFileThatIsTooLargeHasItsOwnFailure() {
        #expect(NoteFailure(VaultError.fileTooLarge("big.md")) == .tooLarge)
        #expect(NoteFailure(VaultError.notFound("a.md")) == .notFound)
    }

    @Test func initialScanListsTopLevelCollapsed() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(!session.isLoading)
        #expect(rowIDs(session) == ["Empty", "Projects", "Inbox.md"])
        #expect(session.rows.map(\.depth) == [0, 0, 0])
        #expect(session.rows[0].isExpandable)  // `placeholder.png` is in it
        #expect(session.rows[1].isExpandable)
    }

    @Test func expandAndCollapse() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.toggle("Projects")
        #expect(rowIDs(session) == ["Empty", "Projects", "Projects/Garden", "Projects/Overview.md", "Inbox.md"])
        session.toggle("Projects/Garden")
        #expect(rowIDs(session).contains("Projects/Garden/Plan.md"))
        #expect(session.rows.first { $0.id == "Projects/Garden/Plan.md" }?.depth == 2)
        session.toggle("Projects")
        #expect(rowIDs(session) == ["Empty", "Projects", "Inbox.md"])
        // The state of the subfolder is kept for the next expansion.
        session.toggle("Projects")
        #expect(rowIDs(session).contains("Projects/Garden/Plan.md"))
    }

    @Test func collapseAllClosesEveryFolder() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.toggle("Projects")
        session.toggle("Projects/Garden")
        session.collapseAll()
        #expect(session.expanded.isEmpty)
        #expect(rowIDs(session) == ["Empty", "Projects", "Inbox.md"])
    }

    @Test func descendingSortKeepsFoldersFirst() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.sortOrder = .nameDescending
        #expect(rowIDs(session) == ["Projects", "Empty", "Inbox.md"])
        session.sortOrder = .nameAscending
        #expect(rowIDs(session) == ["Empty", "Projects", "Inbox.md"])
    }

    @Test func createFolderMakesAFreeNameAndSelectsIt() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let first = await session.createFolder(named: "Projects", in: "")
        #expect(first == "Projects 2")
        let nested = await session.createFolder(named: "New", in: "Projects")
        #expect(nested == "Projects/New")
        #expect(session.selection == "Projects/New")
        #expect(rowIDs(session).contains("Projects/New"))
    }

    @Test func expandingNotesOrUnknownPathsDoesNothing() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.setExpanded("Inbox.md", true)
        session.setExpanded("Nope", true)
        session.setExpanded("", true)
        #expect(session.expanded.isEmpty)
    }

    @Test func selectingNoteOpensIt() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.select("Inbox.md")
        #expect(session.selection == "Inbox.md")
        #expect(await eventually { session.note == .loaded(path: "Inbox.md", text: "# Inbox\n") })
    }

    @Test func selectingFolderKeepsOpenNote() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.select("Inbox.md")
        #expect(await eventually { session.note.path == "Inbox.md" && session.note != .loading(path: "Inbox.md") })
        session.select("Projects")
        #expect(session.selection == "Projects")
        #expect(session.note.path == "Inbox.md")
    }

    @Test func revealExpandsAncestorsAndOpensNote() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.reveal("Projects/Garden/Plan.md")
        #expect(session.expanded == ["Projects", "Projects/Garden"])
        #expect(session.selection == "Projects/Garden/Plan.md")
        #expect(await eventually { session.note == .loaded(path: "Projects/Garden/Plan.md", text: "# Plan\n") })
        #expect(session.breadcrumb.map(\.name) == ["Projects", "Garden", "Plan.md"])
        #expect(session.breadcrumb.map(\.path) == ["Projects", "Projects/Garden", "Projects/Garden/Plan.md"])
    }

    @Test func revealFolderExpandsItAndItsAncestors() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.revealFolder("Projects/Garden")
        #expect(session.expanded == ["Projects", "Projects/Garden"])
        #expect(session.selection == "Projects/Garden")
        #expect(rowIDs(session).contains("Projects/Garden/Plan.md"))
        session.revealFolder("Inbox.md")  // not a folder
        #expect(session.selection == "Projects/Garden")
    }

    @Test func arrowKeysExpandCollapseAndMoveToParent() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.select("Projects")
        session.expandSelection()
        #expect(session.isExpanded("Projects"))
        session.select("Projects/Overview.md")
        session.collapseSelection()
        #expect(session.selection == "Projects")
        session.collapseSelection()
        #expect(!session.isExpanded("Projects"))
    }

    @Test func invalidUTF8IsReportedAsFailure() async throws {
        let folder = try sampleFolder()
        try folder.writeBytes("Broken.md", [0xFF, 0xFE, 0x41])
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.select("Broken.md")
        #expect(await eventually { session.note == .failed(path: "Broken.md", .notUTF8) })
    }

    @Test func staleReadDoesNotOverrideNewerSelection() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.select("Inbox.md")
        session.select("Projects/Overview.md")
        #expect(await eventually { session.note == .loaded(path: "Projects/Overview.md", text: "# Overview\n") })
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.note.path == "Projects/Overview.md")
    }

    // MARK: - Watcher

    @Test func newNoteAppearsInTree() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        try folder.write("Fresh.md")
        #expect(await eventually { rowIDs(session).contains("Fresh.md") })
        #expect(rowIDs(session).firstIndex(of: "Fresh.md")! > rowIDs(session).firstIndex(of: "Projects")!)
    }

    @Test func nativeWatcherReportsNewNote() async throws {
        let folder = try sampleFolder()
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(vault: vault, watcherBackend: .automatic)
        await session.start()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        try folder.write("Native.md")
        #expect(await eventually(timeout: 15) { rowIDs(session).contains("Native.md") })
    }

    @Test func newNoteInExpandedFolderAppears() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.toggle("Projects")
        try folder.write("Projects/Added.md")
        #expect(await eventually { rowIDs(session).contains("Projects/Added.md") })
    }

    @Test func deletedNoteDisappears() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        try folder.remove("Inbox.md")
        #expect(await eventually { !rowIDs(session).contains("Inbox.md") })
    }

    @Test func newFolderWithNotesAppears() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        try folder.write("Brand/New/deep.md")
        #expect(await eventually { session.root.item(at: "Brand/New/deep.md") != nil })
    }

    @Test func renamedFolderReplacesOldPathInTree() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.toggle("Projects")
        try folder.move("Projects", "Work")
        #expect(
            await eventually {
                session.root.item(at: "Work/Overview.md") != nil && session.root.item(at: "Projects") == nil
            })
        #expect(!rowIDs(session).contains("Projects/Overview.md"))
    }

    @Test func attachmentsAppearInTheTree() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        try folder.write("picture.png")
        try folder.write("Fresh.md")
        #expect(await eventually { rowIDs(session).contains("Fresh.md") })
        #expect(await eventually { session.root.item(at: "picture.png")?.kind == .attachment })
        try folder.remove("picture.png")
        #expect(await eventually { session.root.item(at: "picture.png") == nil })
    }

    @Test func editingOpenNoteReloadsText() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.select("Inbox.md")
        #expect(await eventually { session.note == .loaded(path: "Inbox.md", text: "# Inbox\n") })
        try folder.write("Inbox.md", "# Changed\n")
        #expect(await eventually { session.note == .loaded(path: "Inbox.md", text: "# Changed\n") })
    }

    @Test func deletingOpenNoteShowsNotFoundAndClearsSelection() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.select("Inbox.md")
        #expect(await eventually { session.note == .loaded(path: "Inbox.md", text: "# Inbox\n") })
        try folder.remove("Inbox.md")
        #expect(await eventually { session.note == .failed(path: "Inbox.md", .notFound) })
        #expect(session.selection == nil)
    }

    @Test func folderRenameWithOpenNoteInsideReportsNotFound() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.reveal("Projects/Overview.md")
        #expect(await eventually { session.note == .loaded(path: "Projects/Overview.md", text: "# Overview\n") })
        try folder.move("Projects", "Work")
        #expect(await eventually { session.note == .failed(path: "Projects/Overview.md", .notFound) })
    }

    @Test func rescanEventRefreshesWholeTree() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        try folder.write("Quiet.md")
        // Bypass the watcher: an explicit rescan batch must find it.
        await session.handle([.rescan])
        #expect(rowIDs(session).contains("Quiet.md"))
    }

    @Test func refreshSkipsUnchangedNotes() throws {
        let folder = try sampleFolder()
        let vault = try Vault.open(at: folder.url)
        let root = try #require(vault.scan().root.map { TreeItem(node: $0) })
        let outcome = VaultSession.refresh(vault: vault, root: root, batch: [.changed("Inbox.md")])
        #expect(outcome.rescanned.isEmpty)
        #expect(outcome.changedPaths == ["Inbox.md"])
        guard case .success(let tree) = outcome.result else { Issue.record("expected success"); return }
        #expect(tree == root)
    }

    @Test func minimalDropsNestedFolders() {
        #expect(VaultSession.minimal(["a/b", "a", "c", "a/b/c"]).sorted() == ["a", "c"])
        #expect(VaultSession.minimal(["ab", "a"]).sorted() == ["a", "ab"])
    }

    @Test func scanFailureWhenVaultFolderIsGone() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        try FileManager.default.removeItem(at: folder.url)
        await session.reload()
        #expect(session.scanFailure != nil)
        #expect(!session.rows.isEmpty)  // the last known tree stays visible
    }

    @Test(.timeLimit(.minutes(2)))
    func tenThousandNotesProduceRowsQuickly() async throws {
        let folder = try TempFolder()
        try await folder.writeMany(10_000) { "Folder \($0 % 100)/Note \($0).md" }
        // The polling watcher would take a snapshot of 10 000 files every tick; this test is about the rows.
        let session = VaultSession(vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 60))
        await session.start()
        defer { session.stop() }
        #expect(session.rows.count == 100)
        // The CPU time of this thread: a machine busy with other work must not make the rows look slow.
        let elapsed = threadCPUTime { for index in 0..<100 { session.setExpanded("Folder \(index)", true) } }
        #expect(session.rows.count == 10_100)
        #expect(elapsed < .seconds(5))
    }
}

/// How much CPU time the calling thread used while `work` ran.
private func threadCPUTime(_ work: () -> Void) -> Duration {
    func now() -> Duration {
        var spec = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &spec)
        return .seconds(spec.tv_sec) + .nanoseconds(spec.tv_nsec)
    }
    let start = now()
    work()
    return now() - start
}
