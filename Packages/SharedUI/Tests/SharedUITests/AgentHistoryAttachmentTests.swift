import AgentKit
import Foundation
import Testing

@testable import SharedUI

@Suite struct AgentHistoryAttachmentTests {
    private let info = AgentAttachmentInfo(
        name: "report.pdf", kind: .pdf, mimeType: "application/pdf", byteCount: 4_096)

    @Test func theHistoryKeepsTheNameTheTypeAndTheSizeOfAnAttachmentAndNothingElse() throws {
        var user = AgentChatEntry(id: 1, kind: .user(text: "Summarize", note: nil, selectionCharacters: nil))
        user.attachments = [info]
        user.isAttachmentAvailable = true
        let stored = StoredEntry.stored([user, AgentChatEntry(id: 2, kind: .assistant(text: "Done"))]).compactMap(
            \.value)
        #expect(stored.count == 3)
        #expect(stored[1] == .userAttachments([info]))

        let record = ConversationRecord(
            id: UUID(), createdAt: Date(), updatedAt: Date(), title: "T",
            agent: StoredAgent(backend: "api", name: "A"), excludedFolders: [], entries: stored.map { Lossy($0) })
        let data = try ConversationRecord.makeEncoder().encode(record)
        let json = String(bytes: data, encoding: .utf8) ?? ""
        #expect(json.contains("report.pdf") && json.contains("4096"))
        let back = try ConversationRecord.makeDecoder().decode(ConversationRecord.self, from: data)
        #expect(back.entries.compactMap(\.value) == stored)
    }

    @Test func aMessageWithoutAttachmentsSavesNoExtraEntry() {
        let user = AgentChatEntry(id: 1, kind: .user(text: "Hi", note: nil, selectionCharacters: nil))
        #expect(StoredEntry.stored([user]).count == 1)
    }

    @Test func theAttachmentsOfARestoredMessageAreUnavailableAndAnOlderRecordStillReads() throws {
        let restored = AgentChatEntry.Kind.restored(.userAttachments([info]))
        #expect(restored.attachments == [info])
        // An entry of the panel made from the history is not marked as available: the content is gone.
        #expect(AgentChatEntry(id: 1, kind: .assistant(text: "x")).isAttachmentAvailable == false)
        let old = Data(#"{"user":{"text":"Hello"}}"#.utf8)
        #expect(
            try JSONDecoder().decode(StoredEntry.self, from: old)
                == .user(text: "Hello", note: nil, selectionCharacters: nil))
    }
}
