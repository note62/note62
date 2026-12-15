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

    @Test func unlinkedMentionsAreWholeWordsOutsideLinksAndCode() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let result = await session.backlinks(for: "Garden.md")
        // Diary has the name as plain text; Code only inside code, Linked only in a link. Both links here and
        // mentions the name elsewhere, so it is in both lists; Inbox links only, so it is in the first one.
        #expect(result.unlinked.map(\.path).sorted() == ["Alias.md", "Both.md", "Diary.md"])
        let both = try #require(result.unlinked.first { $0.path == "Both.md" })
        #expect(both.line == 4)
        #expect(result.linked.contains { $0.path == "Both.md" })
        let diary = try #require(result.unlinked.first { $0.path == "Diary.md" })
        #expect(diary.term == "garden")
        #expect(diary.line == 2)
        // The alias counts as a mention, too.
        let alias = try #require(result.unlinked.first { $0.path == "Alias.md" })
        #expect(alias.term == "sad")
    }

    @Test func aLockedNoteIsInNeitherList() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let result = await session.backlinks(for: "Garden.md")
        #expect(!result.linked.contains { $0.path.hasSuffix(".n62lock") })
        #expect(!result.unlinked.contains { $0.path.hasSuffix(".n62lock") })
        let locked = await session.backlinks(for: "Secret.md.n62lock")
        #expect(locked == BacklinksResult())
    }

    @Test func linkingAMentionWritesTheLinkAndNothingElse() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let result = await session.backlinks(for: "Garden.md")
        let diary = try #require(result.unlinked.first { $0.path == "Diary.md" })
        #expect(await session.link(diary, to: "Garden.md"))
        let text = try String(contentsOf: folder.url.appendingPathComponent("Diary.md"), encoding: .utf8)
        #expect(text == "# Diary\n\nWent to the [[Garden|garden]] and then to the Garden centre.\n")
        // The new link shows up as a backlink.
        var linked = false
        for _ in 0..<100 where !linked {
            linked = await session.backlinks(for: "Garden.md").linked.contains { $0.path == "Diary.md" }
            if !linked { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(linked)
    }

    @Test func aNoteLeavesTheMentionsWhenNoMentionIsLeftWithoutALink() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let result = await session.backlinks(for: "Garden.md")
        let both = try #require(result.unlinked.first { $0.path == "Both.md" })
        #expect(await session.link(both, to: "Garden.md"))
        var left = true
        for _ in 0..<100 where left {
            let fresh = await session.backlinks(for: "Garden.md")
            left = fresh.unlinked.contains { $0.path == "Both.md" }
            if left { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(!left)
        #expect(await session.backlinks(for: "Garden.md").linked.contains { $0.path == "Both.md" })
    }

    @Test func aMentionThatChangedIsNotLinked() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let result = await session.backlinks(for: "Garden.md")
        let diary = try #require(result.unlinked.first { $0.path == "Diary.md" })
        try folder.write("Diary.md", "# Diary\n\nChanged.\n")
        #expect(!(await session.link(diary, to: "Garden.md")))
        let text = try String(contentsOf: folder.url.appendingPathComponent("Diary.md"), encoding: .utf8)
        #expect(text == "# Diary\n\nChanged.\n")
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
