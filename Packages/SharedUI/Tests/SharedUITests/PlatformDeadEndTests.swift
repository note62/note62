import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The paths that led nowhere on the iPhone and iPad (#1124), played on the Mac with the abilities of those devices.
@MainActor
@Suite struct PlatformDeadEndTests {
    private static let phone = PlatformAbilities(showsViews: false, previewsFiles: true)
    private static let definition = "type: table\n"

    /// A session with a note, a data file and an image, and the paths handed to the viewer.
    private final class Opened {
        var paths: [String] = []
    }

    private func makeSession(
        _ folder: TempFolder, abilities: PlatformAbilities = phone
    ) async throws -> (VaultSession, Opened) {
        try folder.write("A.md", "# A\n")
        try folder.write("data.json", "{\"key\": 1}\n")
        try folder.write("flow.mermaid", "graph TD; A-->B\n")
        try folder.writeBytes("picture.png", [0x89, 0x50, 0x4E, 0x47])
        let session = try await makeIndexedSession(folder)
        session.abilities = abilities
        let opened = Opened()
        session.attachmentOpener = { opened.paths.append($0) }
        session.open("A.md")
        return (session, opened)
    }

    @Test(arguments: ["data.json", "flow.mermaid", "picture.png"])
    func aFileTheSessionIsAskedToOpenGoesToTheViewer(path: String) async throws {
        let folder = try TempFolder()
        let (session, opened) = try await makeSession(folder)
        defer { session.stop() }
        session.open(path)
        #expect(opened.paths == [path])
        #expect(session.openNotePath == "A.md")
        #expect(session.openAttachmentPath == nil)
    }

    @Test(arguments: ["data.json", "picture.png"])
    func aFileChosenInTheTreeOrByALinkGoesToTheViewer(path: String) async throws {
        let folder = try TempFolder()
        let (session, opened) = try await makeSession(folder)
        defer { session.stop() }
        session.reveal(path)
        #expect(opened.paths == [path])
        #expect(session.openNotePath == "A.md")
        #expect(session.openAttachmentPath == nil)
    }

    @Test func aPhoneTabThatIsNotOnScreenShowsNoFile() async throws {
        let folder = try TempFolder()
        let (session, opened) = try await makeSession(folder)
        defer { session.stop() }
        await OpenOwner.run(OpenOwner(isActive: { false }, park: { _, _ in })) { session.open("data.json") }
        #expect(opened.paths.isEmpty)
    }

    @Test func quickOpenOffersTheFilesThatTheViewerShows() async throws {
        let folder = try TempFolder()
        let (session, _) = try await makeSession(folder)
        defer { session.stop() }
        let paths = VaultSession.candidates(tree: session.root, indexed: [], viewedFiles: true).map(\.path)
        #expect(paths.contains("data.json"))
        #expect(paths.contains("flow.mermaid"))
        #expect(!paths.contains("picture.png"))
    }

    @Test func aViewNeverClosesTheNoteWhereViewsCannotBeShown() async throws {
        let folder = try TempFolder()
        let (session, _) = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.openNewView(definition: Self.definition) == nil)
        session.openFixedView(.taskBoard)
        session.showTaskView(.tag("a"))
        #expect(session.openView == nil)
        #expect(session.taskView == nil)
        #expect(session.openNotePath == "A.md")
        #expect(session.tabs.count == 1)
    }

    @Test func theButtonOfAViewBlockIsHiddenWhereViewsCannotBeShown() async throws {
        let folder = try TempFolder()
        let (session, _) = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.previewCustomCSS(nil)?.contains(".view-open") == true)
        session.abilities = PlatformAbilities(showsViews: true, previewsFiles: false)
        #expect(session.previewCustomCSS(nil)?.contains(".view-open") != true)
    }

    @Test func aViewSavedInATabIsNotRestoredWhereViewsCannotBeShown() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let store = MemoryWorkspaceStore()
        let vault = try Vault.open(at: folder.url)
        let before = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), workspaceStore: store)
        await before.start()
        before.open("A.md")
        before.showTaskView(.tag("a"))
        before.stop()
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), workspaceStore: store)
        session.abilities = Self.phone
        await session.start()
        defer { session.stop() }
        #expect(session.taskView == nil)
        #expect(session.openNotePath == "A.md")
        #expect(session.tabs.allSatisfy { $0.view == nil })
    }
}
