import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor @Suite struct CaptureDeskModelTests {
    private func readyNote(_ model: CaptureDeskModel) -> OpenNote? {
        if case .ready(let note) = model.state { return note }
        return nil
    }

    @Test func loadShowsTheNoteWithoutWritingAnything() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        #expect(readyNote(model)?.path == "Inbox/" + CaptureDesk.defaultNoteName())
        #expect(!folder.exists("Inbox"))
    }

    @Test func aLoadWithoutFocusShowsTheNoteAndLeavesTheKeyboard() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        var taken = 0
        model.onNoteShown = { taken += 1 }
        model.takesFocus = false
        await model.load(from: session)
        #expect(readyNote(model) != nil)
        #expect(taken == 0)
        model.focusNote()
        #expect(taken == 1)
    }

    @Test func aCaretAskedElsewhereWhileTheNoteLoadsStaysThere() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        var taken = 0
        model.onNoteShown = { taken += 1 }
        let load = Task { await model.load(from: session) }
        // The load has started and waits for the vault.
        while case .loading = model.state {
            model.takesFocus = false
            await Task.yield()
        }
        await load.value
        #expect(readyNote(model) != nil)
        #expect(taken == 0)
    }

    @Test func anAttachedVaultTakesATaskWithoutShowingANote() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        model.attach(session)
        #expect(readyNote(model) == nil)
        #expect(model.hasVault)
        _ = try await model.addTask("Pay rent", to: .inbox).get()
        #expect(folder.exists("Inbox/Tasks.md"))
        // The note of the window is not made for it.
        #expect(!folder.exists(defaultDeskNote))
    }

    @Test func aLoadThatFinishesAfterANewerOneIsDropped() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "old\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        // Two loads at once (close and reopen while the first read is slow): the second one wins and the first
        // does not replace its editor.
        async let first: Void = model.load(from: session)
        async let second: Void = model.load(from: session)
        _ = await (first, second)
        let shown = try #require(readyNote(model))
        #expect(shown.editor.applyTextChange(to: "old\ntyped\n"))
        await model.load(from: session)
        // Reopened: the typed text was written on close, not dropped by a stale load.
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent(defaultDeskNote), encoding: .utf8)
                == "old\ntyped\n")
    }

    @Test func aClosedDeskHasNoTargetForATaskUntilALoadResolvesOne() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        model.close()
        // The next vault is still being opened: Return must not write into the previous one.
        #expect(await model.addTask("Pay rent") == .failed(message: ""))
        #expect(!folder.exists("Inbox/Tasks.md"))
        #expect(!folder.exists("Journal"))
    }

    @Test func aRetainedNoteIsNotShownAgainAfterItWasClosedForGood() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "a\n")
        let other = try TempFolder()
        let session = try await makeSession(folder)
        let elsewhere = try await makeSession(other)
        defer {
            session.stop()
            elsewhere.stop()
        }
        let model = CaptureDeskModel()
        await model.load(from: session)
        let note = try #require(readyNote(model))
        #expect(note.editor.applyTextChange(to: "a\nunsaved\n"))
        let inbox = folder.url.appendingPathComponent("Inbox").path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: inbox)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: inbox) }
        await model.load(from: elsewhere)  // the failed close retains `note`
        await model.load(from: session)  // it is the active editor again
        #expect(readyNote(model) === note)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: inbox)
        model.close()  // written now: it must not stay retained
        await model.load(from: session)
        let reopened = try #require(readyNote(model))
        #expect(reopened !== note)
        #expect(reopened.text == "a\nunsaved\n")
    }

    @Test func withoutAVaultNothingIsWrittenToTheVaultUsedBefore() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        await model.load(from: nil)
        let result = await model.addTask("Pay rent")
        #expect(result == .failed(message: ""))
        #expect(!folder.exists("Inbox/Tasks.md"))
        #expect(!folder.exists("Journal"))
    }

    @Test func aNoteWrittenByTheDeskOpensAfterTheTreeIsRefreshed() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        let note = try #require(readyNote(model))
        #expect(note.editor.applyTextChange(to: "first\n"))
        model.close()
        // The file is new: the tree of the session does not have it yet, `open` alone would do nothing.
        await session.openAfterRefresh(defaultDeskNote)
        #expect(session.openNotePath == defaultDeskNote)
    }

    @Test func theTextTypedIsWrittenBeforeTheWindowOpensTheNote() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        let note = try #require(readyNote(model))
        #expect(note.editor.applyTextChange(to: "typed just now\n"))
        // The note is new and not written yet: only finishing the desk first puts it on disk for the window.
        #expect(!folder.exists("Inbox/" + CaptureDesk.defaultNoteName()))
        let path = try #require(model.finishForOpening())
        #expect(path == "Inbox/" + CaptureDesk.defaultNoteName())
        #expect(
            try withoutNewID(String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8))
                == "typed just now\n")
        await session.openAfterRefresh(path)
        #expect(session.openNotePath == "Inbox/" + CaptureDesk.defaultNoteName())
        #expect(model.shownPath == nil)
    }

    @Test func finishingADeskWithoutANoteGivesNoPath() {
        #expect(CaptureDeskModel().finishForOpening() == nil)
    }

    @Test func anExternalChangeOfTheNoteShowsInTheOpenDesk() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "old\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        let note = try #require(readyNote(model))
        #expect(note.text == "old\n")
        try folder.write(defaultDeskNote, "old\nfrom sync\n")
        await session.handle([.changed(defaultDeskNote)])
        for _ in 0..<100 where note.text != "old\nfrom sync\n" {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(note.text == "old\nfrom sync\n")
    }

    @Test func aChangeOfAnotherNoteLeavesTheOpenDeskAlone() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "old\n")
        try folder.write("Inbox/Other.md", "x\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        let note = try #require(readyNote(model))
        #expect(note.editor.applyTextChange(to: "old\ntyped\n"))
        try folder.write("Inbox/Other.md", "y\n")
        await session.handle([.changed("Inbox/Other.md")])
        try await Task.sleep(for: .milliseconds(200))
        #expect(note.text == "old\ntyped\n")
    }

    @Test func quittingWritesTheTypedText() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "old\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        let note = try #require(readyNote(model))
        #expect(note.editor.applyTextChange(to: "old\nquit\n"))
        model.flushForQuit()
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent(defaultDeskNote), encoding: .utf8)
                == "old\nquit\n")
    }

    @Test func aNoteThatCouldNotBeWrittenIsKeptPerVault() async throws {
        let folderA = try TempFolder()
        try folderA.write(defaultDeskNote, "a\n")
        let folderB = try TempFolder()
        try folderB.write(defaultDeskNote, "b\n")
        let a = try await makeSession(folderA)
        let b = try await makeSession(folderB)
        defer {
            a.stop()
            b.stop()
        }
        let model = CaptureDeskModel()
        await model.load(from: a)
        let note = try #require(readyNote(model))
        #expect(note.editor.applyTextChange(to: "a\nunsaved\n"))
        // The folder cannot be written: closing fails and the model keeps the note.
        let inbox = folderA.url.appendingPathComponent("Inbox").path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: inbox)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: inbox) }
        await model.load(from: b)
        // Another vault does not show it, and does not throw it away.
        #expect(readyNote(model)?.text == "b\n")
        await model.load(from: a)
        #expect(readyNote(model) === note)
        #expect(readyNote(model)?.text == "a\nunsaved\n")
    }
}
