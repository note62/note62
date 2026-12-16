import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Folders whose name starts with a dot are left out of the sidebar and the choice of a folder, but not out of the
/// tree that links and lookups use (#613).
@MainActor @Suite struct HiddenFolderTests {
    @Test func theSidebarLeavesOutDotFoldersAtEveryLevel() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "a\n")
        try folder.write(".obsidian/notes/x.md", "x\n")
        try folder.write("Sub/.github/workflow.md", "w\n")
        try folder.write("Sub/.hidden", "h\n")
        try folder.write("Sub/b.md", "b\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        session.setExpanded("Sub", true)
        #expect(rowIDs(session) == ["Sub", "Sub/b.md", "a.md"])
        #expect(session.allFolders == ["Sub"])
        #expect(session.root.item(at: ".obsidian/notes/x.md")?.kind == .note)
    }

    @Test func aDotFolderCreatedWhileTheVaultIsOpenStaysHidden() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "a\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        try folder.write(".references/Reference.md", "r\n")
        #expect(await eventually { session.root.item(at: ".references/Reference.md") != nil })
        #expect(rowIDs(session) == ["a.md"])
        #expect(session.allFolders.isEmpty)
    }
}
