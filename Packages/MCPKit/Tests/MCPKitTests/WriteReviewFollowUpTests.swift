import Foundation
import IndexKit
import Testing
import VaultKit

@testable import MCPKit

/// Repeating tasks by id, `move_note` with a BOM and what the index is told about a move.
@Suite("Write tools: follow-ups of the review")
struct WriteReviewFollowUpTests {
    private static let repeating = "# Opakované\n\n- [ ] Zalít květiny every week @2026-12-10\n"

    @Test func aRetryOfACompletedRepeatingTaskByIdDoesNotCompleteTheNextOccurrence() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data(Self.repeating.utf8).write(to: root.appendingPathComponent("O.md"))
        })
        try await env.env.sync()
        let listed = await env.call("list_tasks", ["view": "today", "limit": 100])
        let task = try #require(listed.items.first { $0["text"]?.stringValue == "Zalít květiny" })
        let id = try #require(task["id"]?.stringValue)
        let first = await env.call("update_task", ["id": .string(id), "state": "done"])
        #expect(!first.isError, "\(first.text)")
        let after = try env.text("O.md")
        // The index has not seen the change (the watcher is slow): the retry names the same id and the same line.
        let retry = await env.call("update_task", ["id": .string(id), "state": "done"])
        #expect(retry.isError)
        #expect(retry.text.contains("list the tasks again"))
        #expect(try env.text("O.md") == after)
    }

    @Test func completingARepeatingTaskWithANewDueDateOrPriorityIsRefused() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data(Self.repeating.utf8).write(to: root.appendingPathComponent("O.md"))
        })
        for extra: [String: JSONValue] in [["due": "2026-12-20"], ["priority": "high"]] {
            var arguments: [String: JSONValue] = [
                "path": "O.md", "line": 3, "expected_text": "Zalít květiny", "state": "done",
            ]
            arguments.merge(extra) { $1 }
            let result = await env.call("update_task", arguments)
            #expect(result.isError)
            #expect(result.text.contains("Nothing was changed"))
        }
        #expect(try env.text("O.md") == Self.repeating)
        #expect(env.history.versions.isEmpty)
        // Without the state the due date can still be changed, and a plain task can be completed with a priority.
        let due = await env.call(
            "update_task", ["path": "O.md", "line": 3, "expected_text": "Zalít květiny", "due": "2026-12-20"])
        #expect(!due.isError, "\(due.text)")
    }

    @Test func aMoveKeepsTheBOMOfARewrittenNoteInItsHistoryVersion() async throws {
        let bom = "\u{FEFF}"
        let env = try await WriteEnv(prepare: { root in
            try Data((bom + "# Odkaz\n\nViz [[Servis kola]]\n").utf8).write(to: root.appendingPathComponent("B.md"))
        })
        let result = await env.call(
            "move_note", ["from": "Projects/Kolo/Servis kola.md", "to": "Projects/Kolo/Servis kola 2027.md"])
        #expect(!result.isError, "\(result.text)")
        let saved = try #require(env.history.versions.first { $0.path == "B.md" })
        #expect(Array(saved.data.prefix(3)) == [0xEF, 0xBB, 0xBF])
        #expect(saved.data == Data((bom + "# Odkaz\n\nViz [[Servis kola]]\n").utf8))
        // The note itself keeps its BOM too.
        let now = try Data(contentsOf: env.root.appendingPathComponent("B.md"))
        #expect(Array(now.prefix(3)) == [0xEF, 0xBB, 0xBF])
        #expect((String(bytes: now, encoding: .utf8) ?? "").contains("[[Servis kola 2027]]"))
    }

    @Test func aMoveTellsTheIndexWhatItRewrote() async throws {
        let told = Told()
        let env = try await WriteEnv(configure: { configuration in
            configuration.moved = { receipt, from, to in told.set(receipt, from, to) }
        })
        let result = await env.call(
            "move_note", ["from": "Projects/Kolo/Servis kola.md", "to": "Projects/Kolo/Servis kola 2027.md"])
        #expect(!result.isError, "\(result.text)")
        let call = try #require(told.value)
        let (receipt, from, to) = (call.receipt, call.from, call.to)
        #expect(from == "Projects/Kolo/Servis kola.md" && to == "Projects/Kolo/Servis kola 2027.md")
        #expect(receipt.editedNotes.contains { $0.after == "Daily/2026/2026-12-10.md" })
    }
}

private final class Told: @unchecked Sendable {
    struct Call {
        var receipt: LinkChangeReceipt
        var from: String
        var to: String
    }

    private let lock = NSLock()
    private var stored: Call?
    var value: Call? { lock.withLock { stored } }
    func set(_ receipt: LinkChangeReceipt, _ from: String, _ to: String) {
        lock.withLock { stored = Call(receipt: receipt, from: from, to: to) }
    }
}
