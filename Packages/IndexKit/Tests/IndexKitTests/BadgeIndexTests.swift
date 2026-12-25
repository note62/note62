import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// The badges of the notes in the index (docs/03): what the slash menu offers again.
struct BadgeIndexTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() throws {
        env = try TestVault()
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
    }

    private func badges() async throws -> [String] {
        try await index.badgeUses().map { "\($0.path): \($0.text) \($0.color) \($0.uses)" }.sorted()
    }

    @Test func theBadgesOfANoteAreCountedByTextAndColor() async throws {
        try env.write(
            "a.md",
            """
            ---
            title: "[no]{.badge}"
            ---
            [new]{.badge .green} [new]{.badge .green} [new]{.badge .red} [plain]{.badge}
            `[code]{.badge}` %% [comment]{.badge} %% []{.badge} [other]{.wide}

            ```
            [fenced]{.badge}
            ```

            | State |
            | --- |
            | [done]{.badge .blue .wide} |
            """)
        try await indexer.sync()
        #expect(
            try await badges() == [
                "a.md: done blue 1", "a.md: new green 2", "a.md: new red 1", "a.md: plain gray 1",
            ])
    }

    @Test func anEditedOrRemovedNoteTakesItsBadgesAlong() async throws {
        try env.write("a.md", "[old]{.badge}")
        try env.write("b.md", "[kept]{.badge}")
        try await indexer.sync()
        try env.write("a.md", "[newer text]{.badge .red}")
        try await indexer.sync()
        #expect(try await badges() == ["a.md: newer text red 1", "b.md: kept gray 1"])
        try env.remove("a.md")
        try await indexer.sync()
        #expect(try await badges() == ["b.md: kept gray 1"])
    }

    @Test func anIndexFromBeforeTheBadgesReadsTheNotesAgain() async throws {
        try env.write("a.md", "[old]{.badge}")
        try await indexer.sync()
        let note = try #require(try await index.note(atPath: "a.md"))
        try await index.write { db in
            try db.execute(sql: "DROP TABLE badges")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v7'")
        }
        try index.close()

        let reopened = try env.openIndex()
        #expect(!reopened.wasRebuilt)
        _ = try await VaultIndexer(vault: env.vault, index: reopened).sync()
        #expect(try await reopened.badgeUses().map(\.text) == ["old"])
        #expect(try await reopened.note(atPath: "a.md")?.id == note.id)
    }
}
