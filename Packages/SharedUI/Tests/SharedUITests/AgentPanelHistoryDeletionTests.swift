import Foundation
import Testing

@testable import SharedUI

/// A conversation deleted in one window and still open in another (docs/08).
extension AgentPanelHistoryTests {
    /// Two windows over the same folder: what one deletes does not come back from the other, which has it open.
    @Test func aConversationDeletedInAnotherWindowIsNotWrittenAgain() async throws {
        let first = try await setup([[.text("A.")]])
        defer { finish(first) }
        let second = try await setup(
            [[.text("B.")], [.text("C.")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        #expect(await ask(second, "one"))
        #expect(files(first).count == 1)
        let deleted = try #require(second.panel.conversation?.id)
        first.panel.deleteAllConversations()
        #expect(files(first).isEmpty)
        // The second window changes the conversation it still has open: nothing comes back, and the window moves on.
        #expect(await ask(second, "two"))
        #expect(files(first).isEmpty)
        #expect(second.panel.conversation == nil)
        #expect(await listed(first).isEmpty)
        // The next message starts a conversation of its own.
        #expect(await ask(second, "three"))
        #expect(files(first).count == 1)
        #expect(second.panel.conversation?.id != deleted)
    }

    @Test func aConversationDeletedByIDInAnotherWindowIsNotWrittenAgain() async throws {
        let first = try await setup([[.text("A.")]])
        defer { finish(first) }
        let second = try await setup([[.text("B.")], [.text("C.")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        #expect(await ask(second, "one"))
        let id = try #require(second.panel.conversation?.id)
        first.panel.deleteConversation(id)
        #expect(files(first).isEmpty)
        #expect(await ask(second, "two"))
        #expect(files(first).isEmpty)
        #expect(second.panel.conversation == nil)
    }
}
