import Foundation
import PreviewKit
import Testing
import VaultKit

@testable import SharedUI

/// A link by an alias (`aliases` in the frontmatter, docs/02) leads to the note in the preview as in the editor.
@MainActor
@Suite struct PreviewAliasLinkTests {
    private func indexedSession(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeIndexedSession(folder)
        await session.waitForIndex()
        #expect(await eventually { !session.linkAliases.isEmpty })
        return session
    }

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Inbox.md", "# Inbox\n\n[[Orchard]] [[orchard]] [[Huerto]]\n")
        try folder.write("Garden.md", "---\naliases: [Orchard, Huerto peque\u{f1}o, Tools, pic.png]\n---\n# Garden\n")
        try folder.write("Tools.md", "# Tools\n")
        try folder.write("A/One.md", "---\naliases: [Shared]\n---\n# One\n")
        try folder.write("B/Two.md", "---\naliases: Shared\n---\n# Two\n")
        try folder.writeBytes("attachments/pic.png", [1, 2, 3])
        return folder
    }

    @Test func thePageFindsANoteByItsAlias() async throws {
        let folder = try vaultFolder()
        let session = try await indexedSession(folder)
        defer { session.stop() }
        let host = PreviewHost()
        host.attach(session)
        host.updateLinks(root: session.root, note: "Inbox.md")
        let links = host.controller.environment.links
        // The page looks the text up as it is written and then in lower case.
        #expect(links["Orchard"] == PreviewLinkTarget(path: "Garden.md"))
        #expect(links["orchard"] == PreviewLinkTarget(path: "Garden.md"))
        #expect(links["huerto peque\u{f1}o"]?.path == "Garden.md")
        #expect(links["Huerto"] == nil)
    }

    @Test func aNameOfAFileWinsOverAnAliasAndASharedAliasIsAmbiguous() async throws {
        let folder = try vaultFolder()
        let session = try await indexedSession(folder)
        defer { session.stop() }
        let host = PreviewHost()
        host.attach(session)
        host.updateLinks(root: session.root, note: "Inbox.md")
        let links = host.controller.environment.links
        #expect(links["Tools"]?.path == "Tools.md")
        #expect(links["pic.png"]?.path == "attachments/pic.png")
        #expect(links["Shared"]?.isAmbiguous == true)
        #expect(links["shared"]?.isAmbiguous == true)
    }

    @Test func anExportedNoteHasTheLinksByAliasToo() async throws {
        let folder = try vaultFolder()
        let session = try await indexedSession(folder)
        defer { session.stop() }
        let theme = ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:])
        let exporter = try #require(
            PreviewHost().makeExporter(session: session, note: "Inbox.md", text: "[[Orchard]]\n", theme: theme))
        #expect(exporter.controller.environment.links["Orchard"]?.path == "Garden.md")
    }

    /// The aliases come from the index, after the first drawing of the page: a change of them must reach it.
    @Test func aNewAliasChangesTheRevisionThePreviewFollows() async throws {
        let folder = try vaultFolder()
        let session = try await indexedSession(folder)
        defer { session.stop() }
        let before = session.linkRevision
        try folder.write("Tools.md", "---\naliases: [Shed]\n---\n# Tools\n")
        #expect(await eventually { session.linkAliases["shed"] != nil })
        #expect(session.linkRevision > before)
        let host = PreviewHost()
        host.attach(session)
        host.updateLinks(root: session.root, note: "Inbox.md")
        #expect(host.controller.environment.links["Shed"]?.path == "Tools.md")
    }
}
