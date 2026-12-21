import AgentKit
import Foundation
import PreviewKit
import Testing
import VaultKit

@testable import EditorKit
@testable import SharedUI

@Suite struct ExternalFilePlacementTests {
    @Test func supportsTheRegisteredTypesOnly() {
        let names = ["a.md", "a.MARKDOWN", "a.puml", "a.plantuml", "a.mmd", "a.CSV"]
        for name in names + ["a.json", "a.YAML", "a.yml", "a.xml", "a.html", "a.HTM"] {
            #expect(ExternalFileTypes.isSupported(URL(fileURLWithPath: "/tmp/\(name)")), "\(name)")
        }
        for name in ["a.txt", "a.png", "a", "a.md.bak"] {
            #expect(!ExternalFileTypes.isSupported(URL(fileURLWithPath: "/tmp/\(name)")), "\(name)")
        }
    }

    @Test func findsTheFileBelowTheFolderIgnoringCase() throws {
        let folder = try TempFolder()
        try folder.write("Projects/Plan.md")
        let upper = URL(fileURLWithPath: folder.url.path.uppercased() + "/PROJECTS/PLAN.MD")
        #expect(
            ExternalFilePlacement.relativePath(
                of: folder.url.appendingPathComponent("Projects/Plan.md"), inFolder: folder.url)
                == "Projects/Plan.md")
        // The volume may or may not tell the case (the path of an existing file is returned as it is on disk).
        #expect(
            ExternalFilePlacement.relativePath(of: upper, inFolder: folder.url)?.lowercased() == "projects/plan.md")
    }

    @Test func aSiblingWithTheSamePrefixIsOutside() throws {
        let folder = try TempFolder()
        try folder.write("Vault/a.md")
        try folder.write("Vault2/b.md")
        let vault = folder.url.appendingPathComponent("Vault")
        #expect(
            ExternalFilePlacement.relativePath(of: folder.url.appendingPathComponent("Vault2/b.md"), inFolder: vault)
                == nil)
        #expect(ExternalFilePlacement.relativePath(of: vault, inFolder: vault) == nil)
    }

    @Test func resolvesSymbolicLinksOnBothSides() throws {
        let folder = try TempFolder()
        try folder.write("Real/Note.md")
        let link = folder.url.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: folder.url.appendingPathComponent("Real"))
        let real = folder.url.appendingPathComponent("Real")
        #expect(
            ExternalFilePlacement.relativePath(of: link.appendingPathComponent("Note.md"), inFolder: real) == "Note.md")
        #expect(
            ExternalFilePlacement.relativePath(of: real.appendingPathComponent("Note.md"), inFolder: link) == "Note.md")
    }

    @Test func picksTheFirstFolderThatHoldsTheFile() throws {
        let folder = try TempFolder()
        try folder.write("A/x.md")
        try folder.write("B/y.md")
        let folders = ["A", "B"].map { folder.url.appendingPathComponent($0) }
        let hit = ExternalFilePlacement.firstFolder(
            holding: folder.url.appendingPathComponent("B/y.md"), among: folders)
        #expect(hit?.index == 1)
        #expect(hit?.path == "y.md")
        #expect(
            ExternalFilePlacement.firstFolder(holding: URL(fileURLWithPath: "/nowhere/z.md"), among: folders) == nil)
    }

    @Test func copyNameKeepsTheTypeAndTurnsMarkdownIntoMd() {
        #expect(ExternalFilePlacement.copyName(of: URL(fileURLWithPath: "/x/Plan.markdown")) == ("Plan", "md"))
        #expect(ExternalFilePlacement.copyName(of: URL(fileURLWithPath: "/x/Flow.PUML")) == ("Flow", "puml"))
        #expect(ExternalFilePlacement.copyName(of: URL(fileURLWithPath: "/x/data.v2.csv")) == ("data.v2", "csv"))
    }
}

@MainActor
@Suite struct ExternalFileOpeningTests {
    private func makeModel(
        store: InMemoryVaultStore = InMemoryVaultStore(), bookmarks: FakeBookmarks = FakeBookmarks()
    ) -> AppModel {
        AppModel(
            store: store, bookmarks: bookmarks.service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n") },
            watcherBackend: .polling(interval: 0.1))
    }

    @Test func aFileInTheOpenVaultOpensLikeAClickInTheTree() async throws {
        let folder = try TempFolder()
        try folder.write("Projects/Plan.md", "# Plan\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.openFile(folder.url.appendingPathComponent("projects/PLAN.md"))
        #expect(failure == nil)
        #expect(session.externalFile == nil)
        #expect(session.selection == "Projects/Plan.md")
        #expect(await eventually { session.openNote?.path == "Projects/Plan.md" })
    }

    @Test func aFileOutsideShowsACardReadOnlyAndTouchesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.openFile(outside.url.appendingPathComponent("Loose.md"))
        #expect(failure == nil)
        let card = try #require(session.externalFile)
        #expect(card.text == "# Loose\n")
        #expect(card.name == "Loose.md")
        #expect(card.note.isDirty == false)
        #expect(session.root.item(at: "Loose.md") == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Loose.md").path))
    }

    @Test func openingANoteClosesTheCard() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        await session.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        #expect(session.externalFile != nil)

        session.open("a.md")
        #expect(session.externalFile == nil)
    }

    @Test func theCardReplacesATaskViewAndTheTabOfTheNoteDismissesIt() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        session.open("a.md")
        #expect(await eventually { session.openNote?.path == "a.md" })
        session.showTaskView(.today)
        #expect(session.taskView != nil)

        await session.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        #expect(session.taskView == nil)
        #expect(session.externalFile != nil)

        // The tab of the note is the active one already; clicking it still leaves the card.
        let tab = try #require(session.tabs.first { $0.path == "a.md" }).id
        session.activateTab(tab)
        #expect(session.externalFile == nil)
        #expect(await eventually { session.openNote?.path == "a.md" })
    }

    /// #809: the card has no `openNote`, so the window took "no note" for "nothing to preview" and cleared the preview.
    @Test func theCardHasTextToPreview() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        session.open("a.md")
        #expect(await eventually { session.openNote?.path == "a.md" })
        await session.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        #expect(session.openNote == nil)
        #expect(session.displayedNote?.previewSource.contains("Loose") == true)
        #expect(session.previewIsHidden == false)

        session.closeExternalFile()
        #expect(await eventually { session.openNote?.path == "a.md" })
        #expect(session.previewIsHidden == false)
    }

    /// #820: the tab under the card still holds a view of tasks, and the left panel followed that: it stayed in Tasks.
    @Test func theCardMakesTheLeftPanelShowTheTreeOfNotes() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("README.md", "# Readme\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        session.showTaskView(.today)
        #expect(session.activeContent == .taskView)

        await session.showExternalFile(outside.url.appendingPathComponent("README.md"))
        #expect(session.activeContent.area(current: .tasks) == .files)
        #expect(SidebarFollow().areaAfterContentChange(session.activeContent, current: .tasks, at: Date()) == .files)

        session.closeExternalFile()
        #expect(session.activeContent == .taskView)
    }

    /// #809: the tab keeps the note it had before, so its title was the title of that note.
    @Test func theTabOfTheCardIsNamedAfterTheFile() async throws {
        let folder = try TempFolder()
        try folder.write("Invoices 2026.md", "# I\n")
        let outside = try TempFolder()
        try outside.write("README.md", "# Readme\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        session.open("Invoices 2026.md")
        #expect(await eventually { session.openNote?.path == "Invoices 2026.md" })
        await session.showExternalFile(outside.url.appendingPathComponent("README.md"))
        let tab = try #require(session.activeTab)
        #expect(tab.path == "Invoices 2026.md")
        #expect(session.noteTabTitle(of: tab) == "README.md")

        session.closeExternalFile()
        #expect(session.noteTabTitle(of: tab) == "Invoices 2026")
    }

    /// #809 (Codex): with no tab in the window the card had nothing to close it and no place for the file name.
    @Test func theCardGetsATabWhenTheWindowHasNone() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("README.md", "# Readme\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        session.closeActiveTab()
        #expect(session.tabs.isEmpty)
        await session.showExternalFile(outside.url.appendingPathComponent("README.md"))
        let tab = try #require(session.activeTab)
        #expect(session.noteTabTitle(of: tab) == "README.md")

        session.closeTab(tab.id)
        #expect(session.externalFile == nil)
        #expect(session.tabs.isEmpty)
    }

    @Test func closingTheCardBringsBackTheTaskViewOfTheTab() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        session.showTaskView(.today)
        await session.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        #expect(session.taskView == nil)

        session.closeExternalFile()
        #expect(session.externalFile == nil)
        #expect(session.taskView != nil)
    }

    @Test func aCopyThatEndsAfterANewerFileWasOpenedLeavesTheNewerCard() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("First.md", "# First\n")
        try outside.write("Second.md", "# Second\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        await session.showExternalFile(outside.url.appendingPathComponent("First.md"))
        let first = try #require(session.externalFile)

        // The copy of the first card is under way when the newer file is opened (it could start only after it).
        let copy = Task { await session.copyExternalFileToInbox() }
        while !first.isCopying, session.externalFile === first { await Task.yield() }
        await session.showExternalFile(outside.url.appendingPathComponent("Second.md"))
        let result = await copy.value
        #expect(session.externalFile?.name == "Second.md")
        if case .success(let path) = result {
            #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent(path).path))
        }
    }

    /// Issue #858 (seen in CI): the newer file is still being read when the copy ends. The copy must not navigate away
    /// from it (which dropped the newer file as if the user had gone elsewhere).
    @Test func aCopyThatEndsWhileANewerFileIsReadLeavesTheNewerCard() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("First.md", "# First\n")
        try outside.write("Second.md", "# Second\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        await session.showExternalFile(outside.url.appendingPathComponent("First.md"))

        // The read of the newer file is held until the copy has ended.
        let gate = ReadGate()
        session.externalReads.gate = { await gate.wait() }
        let opening = Task { await session.showExternalFile(outside.url.appendingPathComponent("Second.md")) }
        while !gate.isWaiting { await Task.yield() }
        let result = await session.copyExternalFileToInbox()
        gate.open()
        #expect(await opening.value == nil)
        #expect(session.externalFile?.name == "Second.md")
        let path = try result.get()
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent(path).path))
    }

    @Test func aCSVIsCopiedByteForByte() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let outside = try TempFolder()
        let bytes = Data("\u{FEFF}a,b\r\n\"x\r\ny\",2\r\n".utf8)
        try bytes.write(to: outside.url.appendingPathComponent("data.csv"))
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        await session.showExternalFile(outside.url.appendingPathComponent("data.csv"))

        let path = try await session.copyExternalFileToInbox().get()
        #expect(try Data(contentsOf: folder.url.appendingPathComponent(path)) == bytes)
    }

    @Test func theCaretOfTheNoteIsKeptWhileTheCardCoversIt() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "one\ntwo\nthree\nfour\n")
        let outside = try TempFolder()
        try outside.write("Loose.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        session.open("a.md")
        #expect(await eventually { session.openNote?.path == "a.md" })
        // Line 2 of the file: the editor shows the stable ID in 3 lines above it.
        let frontmatter = (withID("", path: "a.md") as NSString).length
        session.openNote?.editor.selection = NSRange(location: frontmatter + 8, length: 0)

        await session.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        #expect(session.activeTab?.history.current?.line == 5)
    }

    @Test func aFileThatWasStillBeingReadWhenTheUserWentElsewhereIsDropped() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)

        let url = outside.url.appendingPathComponent("Loose.md")
        let shown = Task { await session.showExternalFile(url) }
        // The task runs up to the read off the main thread; the user then opens a note.
        await Task.yield()
        session.open("a.md")
        _ = await shown.value
        #expect(session.externalFile == nil)
    }

    @Test func theAgentGetsNoContextWhileTheCardCoversANote() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        session.open("a.md")
        #expect(await eventually { session.openNote?.path == "a.md" })
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        let panel = AgentPanelModel(session: session, settings: settings, mcpServers: { _ in [] })
        #expect(panel.attachedContext.currentNote == "a.md")

        await session.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        #expect(panel.attachedContext.currentNote == nil)
        panel.shutdown()
    }

    @Test func thePreviewOfACardResolvesNothingFromTheVault() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let host = PreviewHost()
        host.attach(session)
        #expect(!host.isIsolated)
        #expect(host.controller.vaultRoot != nil)

        host.isolate(true)
        #expect(host.isIsolated)
        #expect(host.controller.vaultRoot == nil)
        host.updateLinks(root: session.root, note: "Loose.md")
        #expect(host.controller.environment.links.isEmpty)

        host.isolate(false)
        #expect(host.controller.vaultRoot != nil)
    }

    @Test func theTaskOfAFileFromOutsideDoesNotChangeTheNoteUnderneath() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "- [ ] one\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "- [ ] two\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        session.open("a.md")
        #expect(await eventually { session.openNote?.path == "a.md" })
        await session.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        let host = PreviewHost()
        host.session = session

        host.preview(host.controller, toggleTaskAtLine: 0)
        host.preview(host.controller, setTask: .done, of: .line(0))
        #expect(session.openNote == nil)
        #expect(try String(contentsOf: folder.url.appendingPathComponent("a.md"), encoding: .utf8) == "- [ ] one\n")
        #expect(session.displayedNote?.path == "Loose.md")

        // Closing the card opens the note of the tab again.
        session.closeExternalFile()
        #expect(await eventually { session.openNote?.path == "a.md" })
    }

    @Test func copyToInboxWritesTheCopyOpensItAndLeavesTheOriginal() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Loose.md", "# Existing\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let original = outside.url.appendingPathComponent("Loose.md")
        await session.showExternalFile(original)

        let result = await session.copyExternalFileToInbox()
        guard case .success(let path) = result else {
            Issue.record("copy failed: \(result)")
            return
        }
        #expect(path == "Inbox/Loose 2.md")
        #expect(
            try withoutNewID(String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8))
                == "# Loose\n")
        #expect(try String(contentsOf: original, encoding: .utf8) == "# Loose\n")
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Inbox/Loose.md"), encoding: .utf8)
                == "# Existing\n")
        #expect(session.externalFile == nil)
        #expect(await eventually { session.openNote?.path == path })
    }

    @Test func copyToInboxKeepsTheTypeOfADiagramAndOfACSV() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let outside = try TempFolder()
        try outside.write("flow.puml", "@startuml\n@enduml\n")
        try outside.write("data.csv", "a,b\n1,2\n")
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)

        for (name, expected) in [("flow.puml", "Inbox/flow.puml"), ("data.csv", "Inbox/data.csv")] {
            await session.showExternalFile(outside.url.appendingPathComponent(name))
            let result = await session.copyExternalFileToInbox()
            #expect(try result.get() == expected)
            #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent(expected).path))
        }
    }

    @Test func aFileThatIsNotUTF8IsRefused() async throws {
        let folder = try TempFolder()
        try folder.write("a.md")
        let outside = try TempFolder()
        try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: outside.url.appendingPathComponent("bad.md"))
        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.openFile(outside.url.appendingPathComponent("bad.md"))
        #expect(failure == .notText(name: "bad.md"))
        #expect(model.fileFailure == failure)
        #expect(session.externalFile == nil)
    }

    @Test func aFileInARememberedVaultOpensItsWindow() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let (store, bookmarks) = (InMemoryVaultStore(), FakeBookmarks())
        let model = makeModel(store: store, bookmarks: bookmarks)
        await model.open(folder: folder.url)
        model.closeVault()
        #expect(model.session == nil)
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.openFile(folder.url.appendingPathComponent("a.md"))
        #expect(failure == nil)
        let session = try #require(model.session)
        #expect(await eventually { session.openNote?.path == "a.md" })
    }

    @Test func withoutAnyVaultTheUserIsToldToOpenOne() async throws {
        let outside = try TempFolder()
        try outside.write("Loose.md")
        let model = makeModel()
        let opener = NoteLinkOpener()
        opener.register(model)

        let failure = await opener.openFile(outside.url.appendingPathComponent("Loose.md"))
        #expect(failure == .noVault)
        #expect(model.fileFailure == .noVault)
    }
}

/// Holds a read until the test opens it.
@MainActor
private final class ReadGate {
    private var waiter: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { waiter != nil }

    func wait() async { await withCheckedContinuation { waiter = $0 } }

    func open() {
        waiter?.resume()
        waiter = nil
    }
}
