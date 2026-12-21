import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// 2026-12-11 12:00 in the time zone of the test machine.
private let today: Date = {
    let parts = DateComponents(year: 2026, month: 12, day: 11, hour: 12, minute: 0)
    return NoteDates.calendar.date(from: parts) ?? Date()
}()

private func disk(_ folder: TempFolder, _ path: String) throws -> String {
    try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
}

@MainActor @Suite struct CaptureDeskTargetTests {
    @Test func theTargetIsCaptureUntilTheUserChoosesTodaysNote() throws {
        let scratch = TestDefaults("CaptureDeskTargetTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        #expect(CaptureDesk.storedTarget(defaults) == .capture)
        defaults.set("dailyNote", forKey: CaptureDesk.targetKey)
        #expect(CaptureDesk.storedTarget(defaults) == .dailyNote)
        defaults.set("nonsense", forKey: CaptureDesk.targetKey)
        #expect(CaptureDesk.storedTarget(defaults) == .capture)
    }

    @Test func aDailyNoteThatCannotBeMadeIsAFailureNotAnotherTarget() async throws {
        let folder = try TempFolder()
        // A file where the Journal folder should be: today's note cannot be written.
        try folder.write("Journal", "not a folder")
        let session = try await makeSession(folder)
        session.now = { today }
        defer { session.stop() }
        await #expect(throws: QuickCaptureError.self) { try await session.deskNotePath(for: .dailyNote) }
        let model = CaptureDeskModel()
        await model.load(from: session, target: .dailyNote)
        guard case .failed = model.state else { throw CancellationError() }
        #expect(!folder.exists("Inbox/" + CaptureDesk.defaultNoteName()))
    }

    @Test func theDeskShowsTheNoteItWasLoadedWith() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        session.now = { today }
        defer { session.stop() }
        let model = CaptureDeskModel()
        #expect(model.shownPath == nil)
        await model.load(from: session, target: .dailyNote)
        // The clock moves on: the desk still shows the note of the day it was opened.
        session.now = { today.addingTimeInterval(86_400) }
        #expect(model.shownPath == "Journal/2026-12-11.md")
    }

    @Test func whiteSpaceIsNotShared() {
        #expect(!CaptureDesk.canShare(" \n\t"))
        #expect(CaptureDesk.canShare("a"))
    }

    @Test func todaysNoteIsTheTargetWhenChosen() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        session.now = { today }
        defer { session.stop() }
        #expect(try await session.deskNotePath(for: .capture) == "Inbox/" + CaptureDesk.defaultNoteName())
        #expect(try await session.deskNotePath(for: .dailyNote) == "Journal/2026-12-11.md")
        let model = CaptureDeskModel()
        await model.load(from: session, target: .dailyNote)
        guard case .ready(let note) = model.state else { throw CancellationError() }
        #expect(note.path == "Journal/2026-12-11.md")
    }

    @Test func withoutDailyNotesTheTargetFallsBackToCapture() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.journal, unused: true)
        session.folderRolesDidChange()
        #expect(try await session.deskNotePath(for: .dailyNote) == "Inbox/" + CaptureDesk.defaultNoteName())
        #expect(!folder.exists("Journal"))
    }

    @Test func textThatIsWrittenIsNotLostOnQuit() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "a")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        guard case .ready(let note) = model.state else { throw CancellationError() }
        #expect(note.editor.applyTextChange(to: "a\ntyped"))
        #expect(model.flushForQuit().isEmpty)
        #expect(try disk(folder, defaultDeskNote) == withID("a\ntyped", path: defaultDeskNote))
    }

    @Test func textThatCanBeKeptNowhereIsReportedOnQuit() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "a")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        guard case .ready(let note) = model.state else { throw CancellationError() }
        // The folder cannot be written to: neither the note nor a copy beside it.
        let inbox = folder.url.appendingPathComponent("Inbox").path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: inbox)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: inbox) }
        #expect(note.editor.applyTextChange(to: "a\ntyped"))
        let flushed: [String] = model.flushForQuit()
        let expectedName: String = String(CaptureDesk.defaultNoteName().dropLast(3))
        #expect(flushed == [expectedName])
        // Nothing was closed: the text is still in the editor when the user decides not to quit.
        #expect(note.isDirty)
        guard case .ready = model.state else { throw CancellationError() }
    }

    @Test func theDefaultTargetFollowsAnInboxRoleChangedBeforeTheWatcherSawIt() async throws {
        let folder = try TempFolder()
        try folder.write("Quick/x.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.inbox, to: "Quick")
        // No refresh of the roles in between: the desk reads them itself.
        #expect(try await session.deskNotePath(for: .capture) == "Quick/" + CaptureDesk.defaultNoteName())
    }

    @Test func theDeskOpensAgainWithItsTextWhenTheQuitIsCancelled() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "a")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = CaptureDeskModel()
        await model.load(from: session)
        guard case .ready(let note) = model.state else { throw CancellationError() }
        #expect(note.editor.applyTextChange(to: "a\ntyped"))
        #expect(model.flushForQuit().isEmpty)
        // The app asks the desk to open again (the user stays): the typed text is there.
        await model.load(from: session)
        guard case .ready(let again) = model.state else { throw CancellationError() }
        #expect(again.text == withID("a\ntyped", path: defaultDeskNote))
    }
}
