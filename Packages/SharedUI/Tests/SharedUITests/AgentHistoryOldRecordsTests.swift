import Foundation
import Testing

@testable import SharedUI

@Suite struct AgentHistoryOldRecordsTests {
    @Test func aRecordWithTheNoticesAndCardsOfTheRemovedSafetyStillReads() throws {
        // Conversations saved while Note62 held an ACP agent back (docs/08, "Plná práva"): the notices and cards that
        // are gone are dropped, the rest of the conversation reads.
        var record = ConversationRecord(
            id: UUID(), createdAt: Date(), updatedAt: Date(), title: "Old",
            agent: StoredAgent(backend: "acp", name: "A"),
            excludedFolders: [], entries: [Lossy(.user(text: "Hello", note: nil, selectionCharacters: nil))])
        record.entries.append(Lossy(.assistant(text: "Answer")))
        let data = try ConversationRecord.makeEncoder().encode(record)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var entries = try #require(object["entries"] as? [Any])
        entries.insert(["notice": ["_0": ["agentWriteRefused": ["_0": ["write": [:]]]]]], at: 1)
        entries.insert(["notice": ["_0": ["agentNotRestricted": ["_0": "Claude"]]]], at: 1)
        entries.insert(["notice": ["_0": ["agentModeLoop": [:]]]], at: 1)
        entries.insert(["fileChange": ["_0": ["path": "Garden.md"]]], at: 2)
        entries.append(["permission": ["_0": ["title": "Run"]]])
        object["entries"] = entries
        let old = try JSONSerialization.data(withJSONObject: object)

        let back = try ConversationRecord.makeDecoder().decode(ConversationRecord.self, from: old)
        let kept = back.entries.compactMap(\.value)
        #expect(kept == [.user(text: "Hello", note: nil, selectionCharacters: nil), .assistant(text: "Answer")])
        #expect(back.title == "Old")
    }
}
