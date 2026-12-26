import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The links of the quick actions (docs/10, #1354): a web page may hold one, so it only opens a screen.
@MainActor
@Suite struct QuickLinkTests {
    private let indexFolder: TempFolder

    init() throws {
        indexFolder = try TempFolder()
    }

    private func makeModel() -> AppModel {
        AppModel(
            store: InMemoryVaultStore(), bookmarks: FakeBookmarks().service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n") },
            watcherBackend: .polling(interval: 0.1), indexLocation: .directory(indexFolder.url))
    }

    /// An opener that notes what it was asked to carry out.
    private final class Received {
        var actions: [HomeScreenAction] = []
    }

    private func makeOpener() -> (NoteLinkOpener, Received) {
        let opener = NoteLinkOpener()
        let received = Received()
        opener.performAction = { action, _ in received.actions.append(action) }
        return (opener, received)
    }

    private func url(_ text: String) throws -> URL { try #require(URL(string: text)) }

    private let captureTitles = QuickCaptureModel.Titles(quickNote: "Quick note", photo: "Photo", scan: "Scan")

    /// Every file of the vault with its text, hidden ones left out.
    private func files(_ folder: TempFolder) throws -> [String: Data] {
        let names = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path)
        var found: [String: Data] = [:]
        for name in names where !name.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
            let file = folder.url.appendingPathComponent(name)
            if let data = try? Data(contentsOf: file) { found[name] = data }
        }
        return found
    }

    @Test func onlyTheLinksThemselvesAreRead() throws {
        #expect(HomeScreenAction(link: try url("note62://new-task")) == .newTask)
        #expect(HomeScreenAction(link: try url("note62://scan")) == .scanDocument)
        #expect(HomeScreenAction(link: try url("NOTE62://New-Task/")) == .newTask)
        let others = [
            "note62://new-note", "note62://new", "note62://today", "note62://open", "note62://scanner",
            "note62://scan?text=x", "note62://new-task?title=x", "note62://new-task#x", "note62://new-task/x",
            "note62://scan//", "note62://user@scan", "note62://scan:1", "note62:scan", "note62://app/scan",
            "https://scan", "com.note62.app.action.newTask",
        ]
        for text in others { #expect(HomeScreenAction(link: try url(text)) == nil, "\(text)") }
        // Only what opens a screen has a link: a new note and today's note are files made at once.
        #expect(HomeScreenAction.allCases.filter { $0.link != nil } == [.scanDocument, .newTask])
    }

    /// The link that started the app waits for the window to have its vault back.
    @Test func aLinkThatStartsTheAppWaitsForTheWindow() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (opener, received) = makeOpener()
        opener.handle([try url("note62://new-task"), try url("note62://scan")])
        #expect(received.actions.isEmpty)

        let model = makeModel()
        await model.open(folder: folder.url)
        defer { model.session?.stop() }
        let before = try files(folder)
        opener.register(model)
        #expect(await eventually { received.actions == [.newTask, .scanDocument] })
        #expect(try files(folder) == before)
    }

    /// On an iPad that restores its windows the one used last may not have registered yet.
    @Test func theActionGoesToAWindowThatHasRegistered() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let registered = makeModel()
        let restoring = makeModel()
        await registered.open(folder: folder.url)
        await restoring.open(folder: folder.url)
        defer {
            registered.session?.stop()
            restoring.session?.stop()
        }
        let opener = NoteLinkOpener()
        var taken: [AppModel] = []
        opener.performAction = { _, model in taken.append(model) }
        opener.markActive(restoring)
        opener.register(registered)
        opener.handle([try url("note62://new-task")])
        #expect(await eventually { !taken.isEmpty })
        #expect(taken.first === registered)
    }

    /// The New Note button of a widget asks from inside the app (an intent): it waits for the window like a link,
    /// and no URL leads to the same item.
    @Test func aRequestFromTheAppWaitsForTheWindow() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let (opener, received) = makeOpener()
        var asked = false
        opener.needsWindow = { asked = true }
        opener.request(.newNote)
        #expect(asked && received.actions.isEmpty)

        let model = makeModel()
        await model.open(folder: folder.url)
        defer { model.session?.stop() }
        opener.register(model)
        #expect(await eventually { received.actions == [.newNote] })
    }

    /// The widgets write the links the app reads.
    @Test func theLinksOfTheWidgetsAreRead() throws {
        #expect(HomeScreenAction(link: try url(QuickLink.newTask)) == .newTask)
        #expect(HomeScreenAction(link: try url(QuickLink.scan)) == .scanDocument)
    }

    /// The Mac sets no handler: the links are unknown there and open no window.
    @Test func withoutAHandlerTheLinkIsIgnored() async throws {
        let opener = NoteLinkOpener()
        var asked = false
        opener.needsWindow = { asked = true }
        opener.handle([try url("note62://new-task"), try url("note62://scan")])
        #expect(!asked)
    }

    @Test func anUnknownLinkIsIgnored() throws {
        let (opener, received) = makeOpener()
        var asked = false
        opener.needsWindow = { asked = true }
        opener.handle([try url("note62://new-note"), try url("note62://scan?text=x")])
        #expect(!asked && received.actions.isEmpty)
    }

    @Test func aLinkDoesNotUnlockOrWriteALockedVault() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(store: MemoryKeyStore()))
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.lockNotes()
        #expect(session.locks.state == .locked)
        let before = try files(folder)

        // What the window does with New Task of the menu.
        let text = QuickCaptureModel(session: session, titles: captureTitles)
        await text.beginTextFromOutside(.task)

        #expect(text.textKind == .task && text.draft.isEmpty)
        #expect(session.locks.state == .locked)
        #expect(try files(folder) == before)
    }

    @Test func aLinkLeavesTheUnsavedNoteAsItIs() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        let note = try #require(session.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text = "# A\ntyped, not saved yet\n"
        note.editor.userDidEdit()
        let before = try files(folder)

        let text = QuickCaptureModel(session: session, titles: captureTitles)
        await text.beginTextFromOutside(.task)

        #expect(session.openNote === note && buffer.text == "# A\ntyped, not saved yet\n")
        #expect(note.isDirty)
        #expect(try files(folder) == before)
    }
}
