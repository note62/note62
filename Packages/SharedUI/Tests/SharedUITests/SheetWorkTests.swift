import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

private final class Buffer: EditorBuffer {
    var text = ""
    weak var session: EditorSession?

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) { self.text = text }

    func applyUserEdit(_ edit: TextEdit) {
        replace(edit.range, with: edit.replacement)
        session?.userDidEdit()
    }
}

@MainActor private final class SilentRecorder: VoiceRecording {
    var currentTime: TimeInterval = 0
    var onInterruption: (@MainActor () -> Void)?

    func requestMicrophone() async -> Bool { true }
    func start(at url: URL) throws { try Data([1, 2, 3]).write(to: url) }
    func stop() -> Bool { true }
    func cancel() {}
}

private struct SilentTranscriber: VoiceTranscribing {
    func requestAuthorization() async -> Bool { false }
    func availability(for locale: Locale) -> TranscriptionAvailability { .unavailable }
    func transcribe(_ file: URL, locale: Locale) async throws -> String { "" }
}

/// The properties sheet of `A.md` with a value typed and not written.
@MainActor private struct Typing {
    let folder: TempFolder
    let session: VaultSession
    let model = NotePropertiesModel()

    init() async throws {
        folder = try TempFolder()
        try folder.write("A.md", "---\ntitle: Plan\ntags: [a]\n---\nBody\n")
        try folder.write("Other.md", "---\ntitle: Other\n---\n")
        try folder.write("Sub/C.md", "C\n")
        session = try await makeIndexedSession(folder)
        session.open("A.md")
        _ = await eventually { session.openNote?.path == "A.md" }
        #expect(model.follow(session))
        let property = try #require(model.state.properties.first { $0.key == "title" })
        model.type("Typed", in: property)
        model.typeItem("b", in: "tags")
    }

    func refactor(_ make: (VaultSession) -> RefactorModel?, _ change: (RefactorModel) -> Void) async throws {
        let dialog = try #require(make(session))
        change(dialog)
        await dialog.submit()
        if case .preview = dialog.phase { await dialog.confirm() }
    }

    func rename() async throws {
        try await refactor({ $0.renameModel(for: "A.md") }, { $0.name = "B" })
    }

    func expectDraftWritten(to path: String) async {
        #expect(await eventually { session.openNote?.path == path })
        #expect(model.follow(session))
        let buffer = Buffer()
        if let note = session.openNote {
            buffer.text = note.editor.text
            buffer.session = note.editor
            note.editor.attach(buffer)
        }
        model.commitAll(in: session)
        #expect(session.openNote?.editor.text.contains("title: Typed") == true)
        #expect(session.openNote?.editor.text.contains("b]") == true)
    }
}

@MainActor @Suite struct SheetWorkTests {
    @Test func aDraftIsKeptWhileTheNoteIsBeingReadAgain() async throws {
        let typing = try await Typing()
        defer { typing.session.stop() }
        try await typing.rename()
        // The note at its new place may not be read yet; leaving a field now must not throw the value away.
        typing.model.commit("title", in: typing.session)
        typing.model.commitItem("tags", in: typing.session)
        await typing.expectDraftWritten(to: "B.md")
    }

    @Test func theSheetFollowsAMoveWithItsDraft() async throws {
        let typing = try await Typing()
        defer { typing.session.stop() }
        try await typing.refactor({ $0.moveChooser(for: "A.md") }, { $0.destinationFolder = "Sub" })
        #expect(typing.model.follow(typing.session))
        await typing.expectDraftWritten(to: "Sub/A.md")
    }

    @Test func theSheetClosesForAnotherNoteAndDropsTheDraft() async throws {
        let typing = try await Typing()
        defer { typing.session.stop() }
        typing.session.open("Other.md")
        #expect(await eventually { typing.session.openNote?.path == "Other.md" })
        #expect(!typing.model.follow(typing.session))
        typing.model.commitAll(in: typing.session)
        #expect(typing.session.openNote?.editor.text.contains("Typed") == false)
    }

    @Test func theSheetClosesWhenTheNoteIsLockedAndWritesNothing() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Public.md")
        try await session.locks.unlock(password: "pw")
        session.open("Public.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let model = NotePropertiesModel()
        #expect(model.follow(session))
        model.typeItem("plaintext-draft", in: "tags")
        #expect(session.lockNotes())
        #expect(!model.follow(session))
        model.commitAll(in: session)
        #expect(filesContaining("plaintext-draft", below: folder.url).isEmpty)
        #expect(model.itemText(of: "tags").isEmpty)
    }

    @Test func aTaskKeptOverAnotherVaultIsWrittenToTheDisk() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Tasks.md", "- [ ] first\n")
        let session = try await makeSession(folder)
        session.open("Inbox/Tasks.md")
        #expect(await eventually { session.openNote != nil })
        // Another vault opened in the window: the editor of this one is closed, the capture sheet is still there.
        session.stop()
        try await session.captureTask("second")
        let text = try String(contentsOf: folder.url.appendingPathComponent("Inbox/Tasks.md"), encoding: .utf8)
        #expect(text.contains("first"))
        #expect(text.contains("second"))
    }

    @Test func closingTheVaultWritesWhatIsTyped() async throws {
        let typing = try await Typing()
        typing.session.stop()
        let text = try String(contentsOf: typing.folder.url.appendingPathComponent("A.md"), encoding: .utf8)
        #expect(text.contains("title: Typed"))
        #expect(text.contains("b]"))
    }

    @Test func quittingWritesWhatIsTyped() async throws {
        let typing = try await Typing()
        defer { typing.session.stop() }
        #expect(typing.session.notesAtRiskOnQuit().isEmpty)
        let text = try String(contentsOf: typing.folder.url.appendingPathComponent("A.md"), encoding: .utf8)
        #expect(text.contains("title: Typed"))
    }

    @Test func closingTheVaultDropsAnUnreadableNumber() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\ncount: 3\n---\n")
        let session = try await makeSession(folder)
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        let model = NotePropertiesModel()
        #expect(model.follow(session))
        model.type("three", in: try #require(model.state.properties.first))
        session.stop()
        let text = try String(contentsOf: folder.url.appendingPathComponent("A.md"), encoding: .utf8)
        #expect(text == "---\ncount: 3\n---\n")
    }

    private func host() -> QuickCaptureHost {
        QuickCaptureHost { session in
            let titles = QuickCaptureModel.Titles(quickNote: "Note", photo: "Photo", scan: "Scan")
            let pending = FileManager.default.temporaryDirectory
                .appendingPathComponent("voice-\(UUID().uuidString)", isDirectory: true)
            return (
                QuickCaptureModel(session: session, titles: titles),
                VoiceNoteModel(
                    session: session, recorder: SilentRecorder(), transcriber: SilentTranscriber(),
                    pendingDirectory: pending, title: "Voice", locale: Locale(identifier: "en_US"))
            )
        }
    }

    @Test func aRecordingKeepsItsControlsForAsLongAsTheWindow() async throws {
        let folder = try TempFolder()
        let other = try TempFolder()
        let first = try await makeSession(folder)
        let second = try await makeSession(other)
        defer {
            first.stop()
            second.stop()
        }
        let host = host()
        let voice = host.station(for: first).voice
        voice.open()
        await voice.start()
        #expect(voice.state == .recording)
        #expect(host.station(for: first).voice === voice)
        // Another vault opens in the window while the recording runs.
        #expect(host.station(for: second).voice === voice)
        host.release()
        #expect(host.station?.voice === voice)
        voice.discard()
        voice.close()
        #expect(host.station(for: second).session === second)
        host.release()
        #expect(host.station == nil)
    }
}
