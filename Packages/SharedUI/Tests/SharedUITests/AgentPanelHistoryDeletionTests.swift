import Foundation
import Testing

@testable import SharedUI

/// A conversation deleted in one window and still open in another (docs/08).
extension AgentPanelHistoryTests {
    /// Two windows over the same folder: what one deletes does not come back from the other, which has it open. The
    /// next message of that window goes to a new conversation, and the old text leaves the screen with a notice.
    @Test func aMessageAfterTheConversationWasDeletedElsewhereStartsANewOneAndIsSaved() async throws {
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
        #expect(await ask(second, "two"))
        #expect(second.panel.entries.contains { $0.kind == .notice(.conversationDeleted) })
        #expect(!second.panel.entries.contains { $0.kind == .user(text: "one", note: nil, selectionCharacters: nil) })
        #expect(second.panel.entries.contains { $0.kind == .user(text: "two", note: nil, selectionCharacters: nil) })
        #expect(second.panel.conversation?.id != deleted)
        #expect(files(first).count == 1)
        #expect(files(first) != ["\(deleted).json"])
        #expect(await listed(first).isEmpty)
    }

    @Test func aConversationDeletedByIDElsewhereIsNotWrittenAgainAndTheNextMessageStartsANewOne() async throws {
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
        #expect(second.panel.conversation?.id != id)
        #expect(files(first).count == 1)
        #expect(files(first) != ["\(id).json"])
    }

    /// Saving a deleted conversation writes nothing and leaves the screen alone (a turn that runs goes on).
    @Test func savingADeletedConversationWritesNothingAndKeepsTheTranscript() async throws {
        let first = try await setup([[.text("A.")]])
        defer { finish(first) }
        let second = try await setup([[.text("B.")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        #expect(await ask(second, "one"))
        let count = second.panel.entries.count
        first.panel.deleteAllConversations()
        second.panel.append(.assistant(text: "More."))
        second.panel.saveHistoryNow()
        #expect(files(first).isEmpty)
        #expect(second.panel.entries.count == count + 1)
        #expect(second.panel.conversation != nil)
        #expect(!second.panel.entries.contains { $0.kind == .notice(.conversationDeleted) })
    }

    /// A conversation that is on the screen of the other window and not on the disk yet when everything is deleted.
    @Test func aConversationNotYetOnTheDiskWhenEverythingIsDeletedElsewhereIsNotWrittenLater() async throws {
        let first = try await setup([[.text("A.")]])
        defer { finish(first) }
        let second = try await setup([[.text("B.")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        second.panel.append(.user(text: "unsaved", note: nil, selectionCharacters: nil))
        #expect(second.panel.conversation != nil)
        #expect(files(first).isEmpty)
        first.panel.deleteAllConversations()
        second.panel.saveHistoryNow()
        #expect(files(first).isEmpty)
    }

    /// The end of the window and a nested reset save the conversation too: neither brings a deleted one back.
    @Test func closingOrResettingAWindowDoesNotBringADeletedConversationBack() async throws {
        let first = try await setup([[.text("A.")]])
        defer { finish(first) }
        let second = try await setup([[.text("B.")]], history: first.history, folder: first.folder)
        #expect(await ask(second, "one"))
        first.panel.deleteAllConversations()
        second.panel.append(.assistant(text: "More."))
        second.panel.newConversation()
        #expect(files(first).isEmpty)
        second.panel.append(.user(text: "again", note: nil, selectionCharacters: nil))
        let deleted = try #require(second.panel.conversation?.id)
        second.panel.saveHistoryNow()
        #expect(files(first).count == 1)
        first.panel.deleteAllConversations()
        second.panel.append(.assistant(text: "More."))
        second.panel.shutdown()
        second.session.stop()
        #expect(files(first).isEmpty)
        #expect(second.panel.conversation?.id == deleted)
    }

    /// The notice that the conversation was replaced is not part of the new conversation on the disk.
    @Test func theNoticeOfTheReplacedConversationIsNotSaved() async throws {
        let first = try await setup([[.text("A.")]])
        defer { finish(first) }
        let second = try await setup([[.text("B.")], [.text("C.")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        #expect(await ask(second, "one"))
        first.panel.deleteAllConversations()
        #expect(await ask(second, "two"))
        #expect(second.panel.entries.contains { $0.kind == .notice(.conversationDeleted) })
        let record = try store(second).readPlain(try #require(second.panel.conversation?.id))
        #expect(!record.entries.contains { $0.value.map { if case .notice = $0 { true } else { false } } ?? false })
    }

    /// A chip the person took off stays off in the new conversation: the note is not sent after all.
    @Test func aChipTakenOffStaysOffWhenTheConversationIsReplaced() async throws {
        let first = try await setup([[.text("A.")]])
        defer { finish(first) }
        let second = try await setup([[.text("B.")], [.text("C.")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        second.note.path = "Garden.md"
        second.panel.refreshContext()
        #expect(second.panel.attachedContext.currentNote == "Garden.md")
        second.panel.dismissNoteChip()
        #expect(await ask(second, "one"))
        first.panel.deleteAllConversations()
        #expect(await ask(second, "two"))
        #expect(second.panel.conversation != nil)
        #expect(second.panel.entries.contains { $0.kind == .user(text: "two", note: nil, selectionCharacters: nil) })
        #expect(second.panel.attachedContext.currentNote == nil)
    }

    /// A quick action over a conversation that was deleted elsewhere runs in a new conversation, which is saved.
    @Test func aQuickActionOverADeletedConversationStartsANewOneAndIsSaved() async throws {
        let first = try await setup([[.text("A.")]])
        defer { finish(first) }
        let second = try await setup(
            [[.text("B.")]], history: first.history, folder: first.folder, onDevice: "# Garden\n\nFixed\n")
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        second.note.path = "Garden.md"
        #expect(await ask(second, "one"))
        let deleted = try #require(second.panel.conversation?.id)
        first.panel.deleteAllConversations()
        second.panel.runQuickAction(.fixSpelling, on: .note)
        #expect(await eventually { !second.panel.isRunning })
        second.panel.saveHistoryNow()
        #expect(second.panel.entries.contains { $0.kind == .notice(.conversationDeleted) })
        #expect(second.panel.conversation?.id != deleted)
        #expect(files(first).count == 1)
        #expect(files(first) != ["\(deleted).json"])
    }
}
