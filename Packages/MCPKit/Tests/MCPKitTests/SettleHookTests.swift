import Foundation
import Testing

@testable import MCPKit

/// The host is told before a note is moved or deleted (so an editor can save what is typed in it first).
@Suite(.serialized, .timeLimit(.minutes(1))) struct SettleHookTests {
    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [[String]] = []
        var calls: [[String]] { lock.withLock { stored } }
        func add(_ paths: [String]) { lock.withLock { stored.append(paths) } }
    }

    private static let servis = "Projects/Kolo/Servis kola.md"

    @Test func moveAndDeleteTellTheHostTheNoteFirst() async throws {
        let told = Told()
        let env = try await WriteEnv(configure: { configuration in
            configuration.settle = { told.add($0) }
        })
        let moved = await env.call("move_note", ["from": .string(Self.servis), "to": "Projects/Kolo/Servis 2027.md"])
        #expect(!moved.isError, "\(moved.text)")
        #expect(told.calls == [[Self.servis]])
        let deleted = await env.call("delete_note", ["path": "Projects/Kolo/Servis 2027.md"])
        #expect(!deleted.isError, "\(deleted.text)")
        #expect(told.calls == [[Self.servis], ["Projects/Kolo/Servis 2027.md"]])
    }

    @Test func deletingAFileTellsTheHostToo() async throws {
        let told = Told()
        let env = try await WriteEnv(configure: { $0.settle = { told.add($0) } })
        let unused = "attachments/Nepouzita-2026-10-01-0800.png"
        let result = await env.call("delete_file", ["path": .string(unused)])
        #expect(!result.isError, "\(result.text)")
        #expect(told.calls == [[unused]])
    }

    @Test func editsAndAppendsDoNotNeedIt() async throws {
        let told = Told()
        let env = try await WriteEnv(configure: { configuration in
            configuration.settle = { told.add($0) }
        })
        let appended = await env.call("append_to_note", ["path": .string(Self.servis), "text": "Řádek"])
        #expect(!appended.isError, "\(appended.text)")
        #expect(told.calls.isEmpty)
    }

    @Test func aRefusedMoveDoesNotTouchTheHost() async throws {
        let told = Told()
        let env = try await WriteEnv(configure: { configuration in
            configuration.settle = { told.add($0) }
        })
        let refused = await env.call("move_note", ["from": ".note62/x.md", "to": "X.md"])
        #expect(refused.isError)
        #expect(told.calls.isEmpty)
    }
}
