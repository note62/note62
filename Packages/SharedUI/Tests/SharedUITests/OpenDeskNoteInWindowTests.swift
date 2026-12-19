import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// "Open in Note62" of the quick note, the way the app does it: the desk loads its note in one session, the user
/// types (or not), the desk is finished, and the session of the window opens the path it returned.
@MainActor @Suite struct OpenDeskNoteInWindowTests {
    private func readyNote(_ model: CaptureDeskModel) -> OpenNote? {
        if case .ready(let note) = model.state { return note }
        return nil
    }

    /// Runs the whole flow for `target`; `typed` is the text typed in the desk (`nil`: nothing typed).
    private func openFromDesk(
        target: CaptureDesk.Target, existing: [String: String] = [:], typed: String?
    ) async throws -> (path: String, window: VaultSession, folder: TempFolder) {
        let folder = try TempFolder()
        try folder.write("Other.md", "other\n")
        for (path, text) in existing { try folder.write(path, text) }
        let deskSession = try await makeSession(folder)
        let window = try await makeSession(folder)
        window.open("Other.md")
        defer { deskSession.stop() }
        let model = CaptureDeskModel()
        await model.load(from: deskSession, target: target)
        if let typed {
            let note = try #require(readyNote(model))
            #expect(note.editor.applyTextChange(to: typed))
        }
        let path = try #require(model.finishForOpening())
        await window.openAfterRefresh(path)
        return (path, window, folder)
    }

    @Test func newCaptureNoteWithoutAnyTextOpens() async throws {
        let (path, window, folder) = try await openFromDesk(target: .capture, typed: nil)
        defer {
            window.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(window.openNotePath == path)
        #expect(path == "Inbox/Capture.md")
    }

    @Test func newCaptureNoteWithTextOpens() async throws {
        let (path, window, folder) = try await openFromDesk(target: .capture, typed: "typed\n")
        defer {
            window.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(window.openNotePath == path)
    }

    @Test func existingCaptureNoteOpens() async throws {
        let (path, window, folder) = try await openFromDesk(
            target: .capture, existing: ["Inbox/Capture.md": "old\n"], typed: nil)
        defer {
            window.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(window.openNotePath == path)
    }

    @Test func newDailyNoteWithoutAnyTextOpens() async throws {
        let (path, window, folder) = try await openFromDesk(target: .dailyNote, typed: nil)
        defer {
            window.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(window.openNotePath == path)
    }

    @Test func newDailyNoteWithTextOpens() async throws {
        let (path, window, folder) = try await openFromDesk(target: .dailyNote, typed: "typed\n")
        defer {
            window.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(window.openNotePath == path)
    }
}
