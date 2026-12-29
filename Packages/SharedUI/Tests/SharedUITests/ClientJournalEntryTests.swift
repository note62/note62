import Foundation
import LockKit
import MCPKit
import Testing
import VaultKit

@testable import SharedUI

/// A new entry a program sends over MCP (docs/08, `add_journal_entry`).
@MainActor
@Suite struct ClientJournalEntryTests {
    private let day = JournalDate(year: 2026, month: 12, day: 29)!

    @Test func anEntryOfALockedJournalIsEncryptedWithoutUnlockingIt() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Diary")
        session.locks.lock()
        #expect(session.locks.state == .locked)

        let path = try await session.addClientJournalEntry(to: "Diary", on: day, text: secret)
        #expect(path == "Diary/2026-12-29 2.md.n62lock")
        #expect(session.locks.state == .locked && !session.canRead(path))
        let data = try Data(contentsOf: folder.url.appendingPathComponent(path))
        #expect(data.starts(with: Data("N62LOCK ".utf8)) && data.range(of: Data(secret.utf8)) == nil)

        // Without the keys nothing is written, least of all readable.
        try folder.remove(".note62/lock-keys")
        let before = try everything(folder)
        let error = await #expect(throws: ToolError.self) {
            try await session.addClientJournalEntry(to: "Diary", on: day, text: secret)
        }
        #expect(error?.message == NoteWriteConfiguration.entryNeedsApp)
        #expect(try everything(folder) == before)
    }

    @Test func theErrorOfAJournalThatIsGoneNamesNoPath() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let error = await #expect(throws: ToolError.self) {
            try await session.addClientJournalEntry(to: "Life", on: day, text: "x")
        }
        #expect(error?.message.contains("not found") == true && error?.message.contains("Life") == false)
    }
}
