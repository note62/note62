import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// "Open in Note62" of the quick note: the window shows the note of the desk whatever it showed before.
@MainActor @Suite struct OpenCaptureInWindowTests {
    private let daily = "Journal/2026-12-18.md"

    private func prepared() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write("Other.md", "other\n")
        try folder.write(daily, "daily\n")
        let session = try await makeSession(folder)
        return (folder, session)
    }

    @Test func opensOverAnotherNote() async throws {
        let (folder, session) = try await prepared()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.open("Other.md")
        await session.openAfterRefresh(daily)
        #expect(session.openNotePath == daily)
    }

    @Test func opensOverTheTaskView() async throws {
        let (folder, session) = try await prepared()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.open("Other.md")
        session.openInTab(.tasks(.today))
        #expect(session.taskView != nil)
        await session.openAfterRefresh(daily)
        #expect(session.openNotePath == daily)
        #expect(session.taskView == nil)
    }

    @Test func opensWhenTheNoteIsOpenInAnotherTabBehindTheTaskView() async throws {
        let (folder, session) = try await prepared()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.open(daily)
        session.open("Other.md", inNewTab: true)
        session.openInTab(.tasks(.today))
        await session.openAfterRefresh(daily)
        #expect(session.openNotePath == daily)
        #expect(session.taskView == nil)
    }

    @Test func opensOverAFileFromOutside() async throws {
        let (folder, session) = try await prepared()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let outside = try TempFolder()
        try outside.write("x.md", "outside\n")
        session.open(daily)
        _ = await session.showExternalFile(outside.url.appendingPathComponent("x.md"))
        #expect(session.externalFile != nil)
        await session.openAfterRefresh(daily)
        #expect(session.openNotePath == daily)
        #expect(session.externalFile == nil)
    }
}
