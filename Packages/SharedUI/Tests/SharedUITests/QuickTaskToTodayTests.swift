import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// 2026-12-13 09:05 in the time zone of the test machine.
private let moment: Date = {
    let parts = DateComponents(year: 2026, month: 12, day: 13, hour: 9, minute: 5)
    return NoteDates.calendar.date(from: parts) ?? Date()
}()

@MainActor @Suite struct QuickTaskToTodayTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeSession(folder)
        session.now = { moment }
        return session
    }

    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func taskGoesToTodaysDailyNoteWhichIsMadeAndNotOpened() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let path = try await session.captureTaskToToday("Pay rent")
        #expect(path == "Journal/2026-12-13.md")
        #expect(try text(folder, path).hasSuffix("- [ ] Pay rent\n"))
        #expect(session.openNotePath == nil)
        #expect(!folder.exists("Inbox"))
    }

    @Test func taskIsAppendedToAnExistingDailyNote() async throws {
        let folder = try TempFolder()
        try folder.write("Journal/2026-12-13.md", "# Today\n- [ ] First\n")
        let session = try await session(folder)
        defer { session.stop() }
        try await session.captureTaskToToday("Second\nline")
        #expect(try text(folder, "Journal/2026-12-13.md") == "# Today\n- [ ] First\n- [ ] Second line\n")
    }

    @Test func withoutDailyNotesTheTaskGoesToTheInbox() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.journal, unused: true)
        let path = try await session.captureTaskToToday("Pay rent")
        #expect(path == "Inbox/Tasks.md")
        #expect(try text(folder, path) == "- [ ] Pay rent\n")
        #expect(!folder.exists("Journal"))
    }

    @Test func emptyTextWritesNothing() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        await #expect(throws: QuickCaptureError.empty) { try await session.captureTaskToToday(" \n") }
        #expect(!folder.exists("Journal"))
    }
}
