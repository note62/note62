import Foundation
import Testing

@testable import SharedUI

extension AgentPanelHistoryTests {
    /// What was protected when a conversation began follows a moved locked note and a moved locked folder (docs/16), so
    /// that they are not taken for newly protected.
    @Test func theProtectionOfAConversationFollowsMovedLockedNotesAndFolders() async throws {
        let setup = try await setup([[.text("Fine.")]])
        defer { finish(setup) }
        setup.protectedPaths.override = ["Old/Secret.md.n62lock", "folder:Locked", "Locked/Inner.md.n62lock"]
        #expect(await ask(setup, "Hello"))
        let before = try #require(setup.panel.conversation).started
        #expect(before.contains(ProtectionDigest.of("Old/Secret.md.n62lock")))

        let moved: Set<String> = ["New/Secret.md.n62lock", "folder:Closed", "Closed/Inner.md.n62lock"]
        setup.protectedPaths.override = moved
        setup.panel.followMoves([
            (from: "Old/Secret.md.n62lock", to: "New/Secret.md.n62lock"), (from: "Locked", to: "Closed"),
        ])
        let after = try #require(setup.panel.conversation).started
        for path in moved { #expect(after.contains(ProtectionDigest.of(path)), "\(path)") }
        // A path that was not protected when the conversation began is not made old by a move.
        setup.protectedPaths.override = ["New/Secret.md.n62lock", "Elsewhere/Other.md.n62lock"]
        setup.panel.followMoves([(from: "Somewhere/Other.md.n62lock", to: "Elsewhere/Other.md.n62lock")])
        let last = try #require(setup.panel.conversation).started
        #expect(!last.contains(ProtectionDigest.of("Elsewhere/Other.md.n62lock")))
    }
    /// A protected note that is renamed or moved while the conversation goes on is the same protected note: the
    /// conversation is not reset, as it is for a note that is protected anew.
    @Test func renamingAProtectedNoteDoesNotEndTheConversationButANewlyProtectedOneDoes() async throws {
        let setup = try await setup([[.text("Fine."), .text("Again.")]])
        defer { finish(setup) }
        setup.protectedPaths.override = ["Old/Secret.md.n62lock"]
        #expect(await ask(setup, "Hello"))
        #expect(!setup.panel.entries.isEmpty)

        setup.protectedPaths.override = ["New/Hidden.md.n62lock"]
        setup.panel.followMoves([(from: "Old/Secret.md.n62lock", to: "New/Hidden.md.n62lock")])
        #expect(!setup.panel.endStaleTranscript())
        #expect(!setup.panel.entries.isEmpty)

        // A note that was locked since is new: the conversation may hold its text and ends.
        setup.protectedPaths.override = ["New/Hidden.md.n62lock", "Other.md.n62lock"]
        #expect(setup.panel.endStaleTranscript())
    }
}
