import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// `list_tasks` leaves out the archive unless the folder asked for is in it (docs/07, "Archiv a koš").
struct TaskArchiveScopeTests {
    @Test func listTasksOffersTheArchiveOnlyForAFolderInIt() async throws {
        let env = try await Env { root in
            let archive = root.appendingPathComponent("Archive", isDirectory: true)
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
            try Data("- [ ] Archived task\n".utf8).write(to: archive.appendingPathComponent("Old.md"))
        }
        let before = await env.call("list_tasks", ["view": "no-date", "limit": 100])
        #expect(before.items.contains { $0["text"]?.stringValue == "Archived task" })
        try env.vault.setFolderRole(.archive, to: "Archive")
        let without = await env.call("list_tasks", ["view": "no-date", "limit": 100])
        #expect(!without.items.isEmpty)
        #expect(!without.paths.contains { $0.hasPrefix("Archive/") })
        let named = await env.call("list_tasks", ["view": "no-date", "folder": "Archive", "limit": 100])
        #expect(named.items.compactMap { $0["text"]?.stringValue } == ["Archived task"])
    }
}
