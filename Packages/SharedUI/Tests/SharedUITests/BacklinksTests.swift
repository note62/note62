import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct BacklinksTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Garden.md", "---\naliases: [Sad]\n---\n# Garden\n")
        try folder.write("Inbox.md", "# Inbox\n\nSee [[Garden]] today.\n\nAlso ![[Garden]].\n")
        try folder.write("Work/Todo.md", "- [ ] Water the plants, see [x](../Garden.md)\n")
        // Plain mentions of the name are not backlinks.
        try folder.write("Diary.md", "# Diary\n\nWent to the garden and then to the Garden centre.\n")
        try folder.write("Code.md", "# Code\n\n```\nGarden\n```\n\n`Garden` and [[Garden]]\n")
        try folder.write("Alias.md", "# Alias\n\nThe sad old tree.\n")
        try folder.write("Linked.md", "# Linked\n\nOnly [[Garden|the garden]] here.\n")
        try folder.write("Both.md", "# Both\n\nSee [[Garden]].\n\nThe garden is nice.\n")
        try folder.write("Secret.md.n62lock", "Garden [[Garden]]")
        return folder
    }

    @Test func linesAreSplitAtLFAndLoseTheCROfCRLF() {
        #expect(VaultSession.lines(of: "a\r\nb [[G]]\r\n\r\nc") == ["a", "b [[G]]", "", "c"])
        #expect(VaultSession.lines(of: "a\nb\u{2028}c\u{85}d") == ["a", "b\u{2028}c\u{85}d"])
    }

    @Test func listsTheNotesThatLinkWithTheLines() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let result = await session.backlinks(for: "Garden.md")
        #expect(result.linked.map(\.path) == ["Both.md", "Code.md", "Inbox.md", "Linked.md", "Work/Todo.md"])
        let inbox = try #require(result.linked.first { $0.path == "Inbox.md" })
        #expect(inbox.mentions.map(\.line) == [2, 4])
        #expect(inbox.mentions.first?.text == "See [[Garden]] today.")
        #expect(inbox.title == "Inbox")
    }

    @Test func aLockedNoteIsNotListed() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let result = await session.backlinks(for: "Garden.md")
        #expect(!result.linked.contains { $0.path.hasSuffix(".n62lock") })
        let locked = await session.backlinks(for: "Secret.md.n62lock")
        #expect(locked == BacklinksResult())
    }

    @Test func withoutAnIndexThereAreNoBacklinks() async throws {
        let folder = try vaultFolder()
        let session = try await makeSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(await session.backlinks(for: "Garden.md") == BacklinksResult())
    }
}
