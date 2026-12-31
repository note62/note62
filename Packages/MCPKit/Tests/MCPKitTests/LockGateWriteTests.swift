import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// The write tools and a note whose locking has begun (docs/16).
@Suite struct LockGateWriteTests {
    /// Every tool that keeps the earlier text: once the locking has begun, nothing of the note goes to the history.
    @Test(arguments: ["append_to_note", "delete_note", "move_note", "delete_folder"])
    func nothingIsKeptOfANoteThatIsBeingLocked(tool: String) async throws {
        let env = try await WriteEnv(prepare: { root in
            let folder = root.appendingPathComponent("Zamykane")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("# Deska\n\n[[Uvod]]\n".utf8).write(to: folder.appendingPathComponent("Deska.md"))
        })
        let gate = env.env.configuration.vault.lockGate
        let path = "Zamykane/Deska.md"
        let arguments: [String: JSONValue] =
            switch tool {
            case "append_to_note": ["path": .string(path), "text": "x"]
            case "move_note": ["from": "Uvod.md", "to": "Archiv/Uvod 2.md"]
            case "delete_folder": ["path": "Zamykane"]
            default: ["path": .string(path)]
            }
        gate.begin([path])
        let refused = await env.call(tool, arguments)
        gate.end([path])
        #expect(refused.isError)
        #expect(refused.text.contains("being locked"), "\(refused.text)")
        #expect(!env.history.versions.contains { $0.path == path })
        #expect(try env.text(path) == "# Deska\n\n[[Uvod]]\n")
        // The locking was refused after all: the same call goes through.
        #expect(await !env.call(tool, arguments).isError)
        #expect(env.history.versions.contains { $0.path == path })
    }

    @Test func aLockingThatBeginsWhileAVersionIsKeptWaitsForIt() async throws {
        let env = try await WriteEnv()
        let gate = env.env.configuration.vault.lockGate
        let (waited, done) = AsyncStream.makeStream(of: Bool.self)
        env.history.onPreserve { _ in
            gate.begin(["Uvod.md"])
            DispatchQueue.global().async {
                gate.waitForWriters(of: ["Uvod.md"])
                // The version is there: what the locking forgets now is all there is.
                done.yield(env.history.versions.contains { $0.path == "Uvod.md" })
                done.finish()
            }
        }
        let result = await env.call("append_to_note", ["path": "Uvod.md", "text": "x"])
        #expect(result.isError)
        #expect(await waited.first { _ in true } == true)
        gate.end(["Uvod.md"])
    }
}
