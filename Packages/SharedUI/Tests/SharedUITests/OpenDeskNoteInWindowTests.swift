import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// "Open in Note62" of the quick note, the way the app does it: the desk loads its note in one session, the user
/// types (or not), the desk is finished, and the session of the window opens the path it returned.
@MainActor @Suite struct OpenDeskNoteInWindowTests {
    private struct Opened {
        var path: String
        var window: VaultSession
        var folder: TempFolder
    }

    private func readyNote(_ model: CaptureDeskModel) -> OpenNote? {
        if case .ready(let note) = model.state { return note }
        return nil
    }

    /// Runs the whole flow for `target`; `typed` is the text typed in the desk (`nil`: nothing typed).
    private func openFromDesk(
        target: CaptureDesk.Target, existing: [String: String] = [:], typed: String?,
        prepare: (Vault) throws -> Void = { _ in }
    ) async throws -> Opened {
        let folder = try TempFolder()
        try folder.write("Other.md", "other\n")
        for (path, text) in existing { try folder.write(path, text) }
        try prepare(try Vault.open(at: folder.url))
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
        return Opened(path: path, window: window, folder: folder)
    }

    private func check(_ opened: Opened, expecting path: String? = nil) {
        #expect(opened.window.openNotePath == opened.path)
        if let path { #expect(opened.path == path) }
        opened.window.stop()
        withExtendedLifetime(opened.folder) {}
    }

    @Test func newCaptureNoteWithoutAnyTextOpens() async throws {
        check(try await openFromDesk(target: .capture, typed: nil), expecting: "Inbox/" + CaptureDesk.defaultNoteName())
    }

    @Test func anInboxProtectedMeanwhileGetsNoPlainNote() async throws {
        let folder = try TempFolder()
        let deskSession = try await makeSession(folder)
        let window = try await makeSession(folder)
        defer {
            deskSession.stop()
            window.stop()
        }
        let model = CaptureDeskModel()
        await model.load(from: deskSession)
        // Another device protects the Inbox while the desk shows its new, empty note.
        try LockedFolderStorage(vaultRoot: folder.url).mark("Inbox")
        let path = try #require(model.finishForOpening())
        await window.openAfterRefresh(path)
        #expect(!folder.exists(path))
    }

    @Test func newCaptureNoteWithTextOpens() async throws {
        check(try await openFromDesk(target: .capture, typed: "typed\n"))
    }

    @Test func existingCaptureNoteOpens() async throws {
        check(try await openFromDesk(target: .capture, existing: ["Inbox/Capture.md": "old\n"], typed: nil))
    }

    @Test func aQuickNoteWithAnotherNameOpensEmptyOrWithText() async throws {
        for typed in [nil, "typed\n"] {
            let opened = try await openFromDesk(
                target: .capture, typed: typed, prepare: { try $0.setQuickNote("Inbox/Moje poznámka.md") })
            check(opened, expecting: "Inbox/Moje poznámka.md")
        }
    }

    @Test func aRenamedQuickNoteOpens() async throws {
        let opened = try await openFromDesk(
            target: .capture, existing: ["Inbox/Capture.md": "old\n"], typed: nil,
            prepare: {
                try $0.setQuickNote("Inbox/Capture.md")
                try $0.move(from: "Inbox/Capture.md", to: "Inbox/Zápisník.md")
            })
        check(opened, expecting: "Inbox/Zápisník.md")
        #expect(opened.folder.exists("Inbox/Zápisník.md") && !opened.folder.exists("Inbox/Capture.md"))
    }

    @Test func aQuickNoteThatWasDeletedIsMadeAgainUnderItsName() async throws {
        let opened = try await openFromDesk(
            target: .capture, typed: nil,
            prepare: {
                _ = try $0.writeNote("x\n", to: "Inbox/Zápisník.md")
                try $0.setQuickNote("Inbox/Zápisník.md")
                try $0.moveToTrash("Inbox/Zápisník.md")
            })
        check(opened, expecting: "Inbox/Zápisník.md")
    }

    @Test func newDailyNoteWithoutAnyTextOpens() async throws {
        check(try await openFromDesk(target: .dailyNote, typed: nil))
    }

    @Test func newDailyNoteWithTextOpens() async throws {
        check(try await openFromDesk(target: .dailyNote, typed: "typed\n"))
    }
}
